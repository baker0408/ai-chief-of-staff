#!/bin/bash
# run-evening-prep.sh — Evening scan + brief-draft synthesis.
#
# Runs nightly (recommended: ~9:30 PM, all 7 days) via launchd com.<user>.evening-prep.
# See docs/morning-automation-setup.md for the full launchd plist setup.
#
# ─────────────────────────────────────────────────────────────────────────────
# ARCHITECTURE (evening-prep + deterministic-render split)
#
# This is the RECOMMENDED architecture replacing the legacy "do everything at
# 6 AM" approach. The split:
#
#   EVENING (this script, ~9:30 PM):
#     1. Token / auth refresh FIRST — keeps credentials alive nightly.
#     2. Network wait (Mac may have re-slept after a scheduled wake).
#     3. claude CLI readiness gate.
#     4. Run the LLM scans in PARALLEL — all the intelligence-gathering work.
#        Generous budgets (20 min each), no time pressure.
#     5. Commitment reconciliation (auto-close resolved items).
#     6. Evening synthesis: LLM reads scan output and writes a persisted
#        brief-draft JSON (Today's Play, Overnight Intel, Email Highlights,
#        Claudia Flags, Pattern) to command-center/brief-draft-YYYY-MM-DD.json
#        for tomorrow's morning render. Calendar is intentionally excluded —
#        it must be pulled fresh in the morning.
#
#   MORNING (run-morning-render.sh, ~6 AM weekdays):
#     ~30 seconds, ZERO LLM on the critical path.
#     Reads last night's draft + fresh calendar + DB fires. Always ships.
#
# KEY INVARIANT: If this job does not run (Mac closed, network failure, pmset
# wake miss), the morning render STILL ships a valid brief from Active Board +
# calendar + a clear staleness note. Missing evening draft = less intel, NOT
# a failure. The brief always gets to you.
#
# ─────────────────────────────────────────────────────────────────────────────
# CEILING PATTERN (external-watcher pgid-SIGKILL)
#
# This script has a 3-hour hard ceiling. It uses the CORRECT ceiling pattern:
# an EXTERNAL background watcher that does `kill -KILL -$PGID`.
#
# Why NOT `kill -TERM $PPID` from a child subshell:
#   When bash is running a synchronous foreground child (e.g., a claude CLI
#   scan), SIGTERM sent to the parent bash process is DEFERRED — the signal
#   queues but never delivers until the foreground child exits. If the child
#   is hung, SIGTERM never lands. The ceiling never fires.
#
# The fix: capture $PGID at script start → background watcher sleeps N seconds
# → `kill -KILL -$PGID`. SIGKILL cannot be deferred or caught. Delivers even
# to a bash shell blocked on a synchronous foreground child.
# ─────────────────────────────────────────────────────────────────────────────
#
# RELIABILITY PRIMITIVES IN USE (see docs/reliability-gotchas.md for details):
#   - caffeinate: holds Mac awake for script duration (macOS-specific)
#   - Lockfile: mkdir-atomic + kill -0 liveness + age backstop
#   - External-watcher pgid-SIGKILL ceiling (NOT kill -TERM $PPID)
#   - _start_timer: two-stage SIGTERM + SIGKILL per scan with >/dev/null 2>&1 &
#     redirect to prevent $() command-substitution blocking (see comment in fn)
#   - set +e / set -e wrapping around every phase call (Iron Law 4)
#   - BSD mktemp: no suffix on templates (Iron Law 1)
#   - claude --print: always </dev/null (Iron Law 2)
#   - PATH exported explicitly (Iron Law 3)

set -uo pipefail

# ─────────────────────────────────────────────────────────────────────────────
# KEEP-AWAKE: pmset wakes the Mac for the scheduled trigger, but a bare wake
# drifts back to sleep within ~2 minutes if nothing holds the system up.
# caffeinate -w $$ pins the Mac awake for the lifetime of THIS process:
#   -i  prevent idle sleep
#   -m  prevent disk sleep
#   -s  prevent system sleep (survives lid-closed on AC)
# The caffeinate process dies automatically when this script exits.
# Linux users: use `systemd-inhibit --what=sleep:handle-lid-switch ...` instead.
# ─────────────────────────────────────────────────────────────────────────────
caffeinate -i -m -s -w $$ &

export HOME="${HOME:-$HOME}"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${HOME}/.local/bin"

# ─────────────────────────────────────────────────────────────────────────────
# CONFIGURATION — edit these for your environment
# ─────────────────────────────────────────────────────────────────────────────
PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
LOG_FILE="${PROJECT_DIR}/logs/evening-prep.log"

# Optional API keys — load from macOS Keychain if available.
# Replace "aicos" with your keychain service name, or set env vars directly.
if command -v security >/dev/null 2>&1; then
  export PINECONE_API_KEY=$(security find-generic-password -a "aicos" -s "PINECONE_API_KEY" -w 2>/dev/null || echo "")
  export GEMINI_API_KEY=$(security find-generic-password -a "aicos"  -s "GEMINI_API_KEY"  -w 2>/dev/null || echo "")
fi

# ─────────────────────────────────────────────────────────────────────────────
TODAY=$(date +%Y-%m-%d)
# brief-draft is written for the SAME day when this job runs in the early
# morning (e.g. 5:30 AM). If you run this at 9:30 PM the prior night, change
# TOMORROW to: $(date -v+1d +%Y-%m-%d)  [macOS] or $(date -d '+1 day' +%Y-%m-%d) [Linux]
TOMORROW="$TODAY"

cd "$PROJECT_DIR"

# ─────────────────────────────────────────────────────────────────────────────
# LOG ROTATION — keep last 2000 lines
# ─────────────────────────────────────────────────────────────────────────────
mkdir -p "${PROJECT_DIR}/logs"
if [ -f "$LOG_FILE" ] && [ "$(wc -l < "$LOG_FILE")" -gt 2500 ]; then
    tail -2000 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
fi

{
echo ""
echo "==============================================================="
echo "EVENING PREP — ${TODAY} (brief-draft for ${TOMORROW})"
echo "Started: $(date '+%Y-%m-%d %H:%M:%S')"
echo "==============================================================="
echo ""
} >> "$LOG_FILE"

START_TS=$(date +%s)

# ─────────────────────────────────────────────────────────────────────────────
# LOCKFILE GUARD
#
# Uses mkdir atomicity — mkdir either succeeds (we own the lock) or fails
# (another instance holds it). Stale lock detection:
#   1. Age backstop: any lock older than LOCK_STALE_MAX is definitionally stale.
#   2. PID liveness: `kill -0 $PID` checks if the process still exists without
#      sending a real signal. Dead PID = stale lock.
# Both checks are needed: a process can die without cleaning up its lockfile.
# ─────────────────────────────────────────────────────────────────────────────
LOCK_DIR="${PROJECT_DIR}/logs/.evening-prep.lock"
LOCK_STALE_MAX=12600   # 3.5 hours — generous; any real run has a 3h ceiling

_acquire_lock() {
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    local LOCK_PID LOCK_TS LOCK_AGE
    LOCK_PID=$(cat "${LOCK_DIR}/pid" 2>/dev/null || echo "")
    LOCK_TS=$(cat "${LOCK_DIR}/created_ts" 2>/dev/null || echo 0)
    LOCK_AGE=$(( $(date +%s) - LOCK_TS ))

    if [ "$LOCK_AGE" -gt "$LOCK_STALE_MAX" ]; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') stale evening-prep lock (age ${LOCK_AGE}s) — clearing" >> "$LOG_FILE"
      rm -rf "$LOCK_DIR"
      mkdir "$LOCK_DIR" 2>/dev/null || return 1
      echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"; return 0
    fi
    # kill -0 checks existence without sending a signal
    if ! [[ "${LOCK_PID:-}" =~ ^[0-9]+$ ]] || ! kill -0 "$LOCK_PID" 2>/dev/null; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') stale evening-prep lock (dead PID ${LOCK_PID:-?}) — clearing" >> "$LOG_FILE"
      rm -rf "$LOCK_DIR"
      mkdir "$LOCK_DIR" 2>/dev/null || return 1
      echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"; return 0
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') evening-prep already running (PID ${LOCK_PID}, age ${LOCK_AGE}s) — exiting" >> "$LOG_FILE"
    return 1
  fi
  echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"
  return 0
}

if ! _acquire_lock; then
  exit 0
fi

# ─────────────────────────────────────────────────────────────────────────────
# CEILING — 3-hour hard limit using the EXTERNAL-WATCHER pgid-SIGKILL pattern.
#
# How it works:
#   1. Capture the process group ID (PGID) at script start.
#   2. Launch a background watcher subshell: sleep $CEILING_SECS → kill -KILL -$PGID
#   3. `kill -KILL -$PGID` sends SIGKILL to every process in the group.
#      SIGKILL cannot be deferred, ignored, or caught — it delivers immediately,
#      even if the main bash process is blocked on a synchronous foreground child.
#
# Why NOT `kill -TERM $PPID` from a child:
#   SIGTERM to a parent bash process is deferred while bash runs a synchronous
#   foreground child. If that child is a hung `claude --print` call, the signal
#   queues but never delivers until the child exits — by which time the next
#   phase has started and defers it again. Effectively: the ceiling never fires.
# ─────────────────────────────────────────────────────────────────────────────
CEILING_SECS=10800   # 3 hours — backstop for a wedged process
OWN_PGID=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')
OWN_PGID="${OWN_PGID:-$$}"
CEILING_FIRED_FLAG="${PROJECT_DIR}/logs/.evening-ceiling-fired-${TODAY}"
CEILING_WATCHER_PID=""

cleanup() {
  [ -n "${CEILING_WATCHER_PID:-}" ] && kill "${CEILING_WATCHER_PID}" 2>/dev/null || true
  rm -rf "$LOCK_DIR"
  rm -f "$CEILING_FIRED_FLAG"
}
trap cleanup EXIT INT TERM

# External ceiling watcher — independent background subshell, not a child
(
  sleep $CEILING_SECS
  echo "$(date '+%Y-%m-%d %H:%M:%S') EVENING CEILING HIT (${CEILING_SECS}s) — killing process group ${OWN_PGID}" >> "$LOG_FILE"
  touch "$CEILING_FIRED_FLAG"
  kill -KILL -"$OWN_PGID" 2>/dev/null || true
) &
CEILING_WATCHER_PID=$!

echo "▸ Evening prep started (ceiling: ${CEILING_SECS}s, PGID: ${OWN_PGID})" >> "$LOG_FILE"

# ─────────────────────────────────────────────────────────────────────────────
# PHASE E0: Network wait
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase E0: Network wait..." >> "$LOG_FILE"
bash scripts/wait-for-network.sh >> "$LOG_FILE" 2>&1 || echo "⚠ Network wait timed out — scans may fail" >> "$LOG_FILE"

# ─────────────────────────────────────────────────────────────────────────────
# PHASE E0.4: Auth / token refresh FIRST
#
# If your MCP server uses a refreshable auth token (e.g. an OAuth token with a
# ~24h lifetime), refresh it HERE before any scans attempt to use it. Running
# the refresh nightly in this script means:
#   - Tokens never expire silently mid-scan
#   - Even if your dedicated refresh job missed a run, this catches it
#   - The weekend gap (Fri night → Mon morning ~60h) is covered if you run
#     this script all 7 days
#
# Non-fatal: refresh failure is logged but scans proceed. They'll fail at the
# MCP layer and the watchdog will flag it at 8:15 AM if needed.
#
# Implement your refresh as scripts/refresh-auth-token.sh (or similar).
# Generic pattern: if the tool is installed AND the token is expired, refresh it.
# Classify "keeping session" / "already valid" responses as SUCCESS (exit 0),
# not failure — they mean the token is fine and no refresh was needed.
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase E0.4: Auth token refresh..." >> "$LOG_FILE"
if [ -f "scripts/refresh-auth-token.sh" ]; then
  set +e
  bash scripts/refresh-auth-token.sh >> "$LOG_FILE" 2>&1
  TOKEN_EXIT=$?
  set -e
  if [ "$TOKEN_EXIT" -ne 0 ]; then
    echo "  ⚠ Token refresh failed (exit ${TOKEN_EXIT}) — scans may fail" >> "$LOG_FILE"
  else
    echo "  ✓ Token refreshed" >> "$LOG_FILE"
  fi
else
  echo "  (no scripts/refresh-auth-token.sh found — skipping)" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────────────────
# PHASE E0.6: claude CLI readiness gate
# (sfproxy-style gateways can be cold at 9:30 PM if the Mac slept)
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase E0.6: claude CLI readiness gate..." >> "$LOG_FILE"
set +e
bash scripts/wait-for-claude-cli.sh >> "$LOG_FILE" 2>&1
CLAUDE_GATE_EXIT=$?
set -e
if [ "$CLAUDE_GATE_EXIT" -ne 0 ]; then
  echo "  ⚠ claude CLI gateway never responded — LLM scans will likely fail" >> "$LOG_FILE"
else
  echo "  ✓ claude CLI gateway responding" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────────────────
# PHASE E1: Parallel LLM scans — ALL with generous budgets (20 min each)
#
# These are the same scan scripts as the morning routine (phase2a-scans.sh and
# its component scripts), but run NOW with pressure completely off. If a scan
# takes 15 minutes, that's fine.
#
# USER-CONFIGURABLE SCAN LIST: replace or add scans here for your workflow.
# The generic examples (claudia-flags, yesterday's activity, email, meeting
# commits) are the most broadly applicable. Add your own domain-specific scans
# (e.g. a Slack leadership channel scan, a deal-update scan) by adding new
# scan scripts and parallel blocks following the same pattern.
#
# TWO-STAGE KILL per scan (_start_timer):
#   SIGTERM at budget (gives the process a chance to clean up).
#   SIGKILL 15s later (force-kill if it ignored SIGTERM).
#
# CRITICAL: the _start_timer function redirects backgrounded timer subshells
# with >/dev/null 2>&1 &. Without this redirect, the `( sleep N && ... ) &`
# jobs inherit the stdout pipe of the enclosing $() command substitution.
# $() does not return until that pipe reaches EOF — which a backgrounded
# `sleep 1200` holds open for the full budget. Result: the FIRST call to
# `VAR=$(_start_timer ...)` blocks for the entire scan budget (1200s) before
# any scan runs. The >/dev/null redirect detaches the timer subshells from the
# capture pipe so $() returns immediately.
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase E1: parallel scans (budget: 1200s each)..." >> "$LOG_FILE"

KILL_TIMER_CLAUDIA=""; KILL_TIMER_ACTIVITY=""; KILL_TIMER_EMAIL=""
KILL_TIMER_MEETING=""

_start_timer() {
  local scan_pid=$1 budget=$2 kill_var=$3
  # >/dev/null 2>&1 & is REQUIRED here. See comment in Phase E1 block above.
  ( sleep "$budget" && kill -TERM "$scan_pid" 2>/dev/null ) >/dev/null 2>&1 &
  local term_timer=$!
  ( sleep $(( budget + 15 )) && kill -KILL "$scan_pid" 2>/dev/null ) >/dev/null 2>&1 &
  local kill_timer=$!
  eval "$kill_var=$kill_timer"
  echo "$term_timer"
}

SCAN_BUDGET=1200   # 20 minutes per scan — generous; pressure is off

# ── Scan 1: Claudia / AI-assistant emoji flags ────────────────────────────
bash scripts/scan-claudia-flags.sh >> "$LOG_FILE" 2>&1 &
CLAUDIA_PID=$!
TERM_CLAUDIA=$(_start_timer $CLAUDIA_PID $SCAN_BUDGET KILL_TIMER_CLAUDIA)

# ── Scan 2: Yesterday's outbound activity ─────────────────────────────────
bash scripts/scan-yesterdays-activity.sh >> "$LOG_FILE" 2>&1 &
ACTIVITY_PID=$!
TERM_ACTIVITY=$(_start_timer $ACTIVITY_PID $SCAN_BUDGET KILL_TIMER_ACTIVITY)

# ── Scan 3: Email ─────────────────────────────────────────────────────────
bash scripts/scan-email.sh >> "$LOG_FILE" 2>&1 &
EMAIL_PID=$!
TERM_EMAIL=$(_start_timer $EMAIL_PID $SCAN_BUDGET KILL_TIMER_EMAIL)

# ── Scan 4: Meeting commits ────────────────────────────────────────────────
bash scripts/scan-meeting-commits.sh >> "$LOG_FILE" 2>&1 &
MEETING_PID=$!
TERM_MEETING=$(_start_timer $MEETING_PID $SCAN_BUDGET KILL_TIMER_MEETING)

# ADD YOUR DOMAIN-SPECIFIC SCANS HERE following the same pattern:
# bash scripts/scan-your-thing.sh >> "$LOG_FILE" 2>&1 &
# YOUR_PID=$!
# KILL_TIMER_YOUR=""
# TERM_YOUR=$(_start_timer $YOUR_PID $SCAN_BUDGET KILL_TIMER_YOUR)

# ── Wait for all scans ────────────────────────────────────────────────────
wait $CLAUDIA_PID  2>/dev/null; CLAUDIA_EXIT=$?
kill $TERM_CLAUDIA  2>/dev/null; kill $KILL_TIMER_CLAUDIA  2>/dev/null || true
echo "  ▸ Claudia flags scan done (exit $CLAUDIA_EXIT)" >> "$LOG_FILE"

wait $ACTIVITY_PID 2>/dev/null; ACTIVITY_EXIT=$?
kill $TERM_ACTIVITY 2>/dev/null; kill $KILL_TIMER_ACTIVITY 2>/dev/null || true
echo "  ▸ Activity scan done (exit $ACTIVITY_EXIT)" >> "$LOG_FILE"

wait $EMAIL_PID    2>/dev/null; EMAIL_EXIT=$?
kill $TERM_EMAIL    2>/dev/null; kill $KILL_TIMER_EMAIL    2>/dev/null || true
echo "  ▸ Email scan done (exit $EMAIL_EXIT)" >> "$LOG_FILE"

wait $MEETING_PID  2>/dev/null; MEETING_EXIT=$?
kill $TERM_MEETING  2>/dev/null; kill $KILL_TIMER_MEETING  2>/dev/null || true
echo "  ▸ Meeting commits scan done (exit $MEETING_EXIT)" >> "$LOG_FILE"

echo "=== Phase E1 scans done (claudia=$CLAUDIA_EXIT activity=$ACTIVITY_EXIT email=$EMAIL_EXIT meeting=$MEETING_EXIT) ===" >> "$LOG_FILE"

# Classify scan criticality — which failures block the brief?
# activity + email are load-bearing (intelligence sources for the brief).
# claudia + meeting are enrichment (fail-soft: logged but brief still ships).
E1_CRITICAL_FAIL=0
for pair in "activity:$ACTIVITY_EXIT" "email:$EMAIL_EXIT"; do
  name="${pair%%:*}"; code="${pair##*:}"
  if [ "$code" -ne 0 ]; then
    echo "  ✗ LOAD-BEARING scan failed: $name (exit $code) — brief will note missing intel" >> "$LOG_FILE"
    E1_CRITICAL_FAIL=1
  fi
done

# ─────────────────────────────────────────────────────────────────────────────
# PHASE E1.5: Commitment reconciliation
#
# Reads scan output and auto-closes Active Board items where evidence shows
# the user already handled them. Non-fatal — failure never blocks Phase E2.
# Adjust the script path / invocation to your system's reconciliation tool.
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase E1.5: Commitment reconciliation..." >> "$LOG_FILE"

if [ -f "scripts/reconcile-commitments.py" ]; then
  RECONCILE_OUT=$(mktemp /tmp/aicos-reconcile-out-XXXXXX)
  # NOTE: no suffix on mktemp template — BSD mktemp ignores XXXXXX with a suffix
  RECONCILE_BUDGET=1200   # 20 min

  set +e
  python3 scripts/reconcile-commitments.py > "$RECONCILE_OUT" 2>&1 &
  RECONCILE_PID=$!

  ( sleep "$RECONCILE_BUDGET" && kill -TERM "$RECONCILE_PID" 2>/dev/null ) >/dev/null 2>&1 &
  RECONCILE_TERM_PID=$!
  ( sleep $(( RECONCILE_BUDGET + 15 )) && kill -KILL "$RECONCILE_PID" 2>/dev/null ) >/dev/null 2>&1 &
  RECONCILE_KILL_PID=$!

  wait "$RECONCILE_PID" 2>/dev/null
  RECONCILE_EXIT=$?
  kill "$RECONCILE_TERM_PID" 2>/dev/null || true
  kill "$RECONCILE_KILL_PID" 2>/dev/null || true
  set -e

  cat "$RECONCILE_OUT" >> "$LOG_FILE"

  if [ "$RECONCILE_EXIT" -eq 143 ]; then
    echo "  ⚠ Reconcile timed out after ${RECONCILE_BUDGET}s — some items may not be auto-closed; E2 continues" >> "$LOG_FILE"
  elif grep -q "PHASE_RECONCILE_COMPLETE" "$RECONCILE_OUT"; then
    echo "  ✓ Reconcile done (exit ${RECONCILE_EXIT})" >> "$LOG_FILE"
  else
    echo "  ⚠ Reconcile failed or sentinel missing (exit ${RECONCILE_EXIT}) — E2 continues unaffected" >> "$LOG_FILE"
  fi
  rm -f "$RECONCILE_OUT"
else
  echo "  (no scripts/reconcile-commitments.py found — skipping)" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────────────────
# PHASE E2: Evening synthesis — write persisted brief-draft for tomorrow
#
# This LLM call reads today's scan artifacts and writes the JUDGMENT sections
# (Today's Play, Overnight Intel, Email Highlights, Claudia Flags, Pattern) to
# command-center/brief-draft-YYYY-MM-DD.json.
#
# What is NOT in the draft: calendar (must be morning-fresh — a meeting can be
# added or changed overnight). The morning render merges (a) this draft with
# (b) a fresh calendar pull.
#
# Draft JSON schema (what render-brief.py reads tomorrow morning):
#   {
#     "schema_version": 1,
#     "generated_at": "<ISO-8601 timestamp>",
#     "for_date": "YYYY-MM-DD",      # the date of the morning render
#     "scan_exits": { ... },          # exit codes of the Phase E1 scans
#     "fires_md": "",                 # intentionally empty — render pulls from DB
#     "todays_play_md": "...",
#     "overnight_intel_md": "...",
#     "email_highlights_md": "...",
#     "claudia_flags_md": "...",
#     "pattern_md": ""               # omit if no pattern across 3+ sources
#   }
#
# If synthesis fails, the morning render degrades gracefully (falls back to
# Active Board + calendar + a clear staleness note). The brief always ships.
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase E2: Evening synthesis → brief-draft for ${TOMORROW}..." >> "$LOG_FILE"

DRAFT_FILE="${PROJECT_DIR}/command-center/brief-draft-${TOMORROW}.json"
mkdir -p "${PROJECT_DIR}/command-center"

# Build synthesis prompt — no suffix on mktemp template (BSD mktemp Iron Law)
PROMPT_FILE=$(mktemp /tmp/aicos-evening-synthesis-XXXXXX)

cat > "$PROMPT_FILE" <<'PROMPT_BODY'
You are running HEADLESSLY. No human in this conversation. Your job: write the
synthesized brief draft sections for tomorrow to a JSON file.

TODAY is __TODAY__.
TOMORROW (the date the brief is for) is __TOMORROW__.

## Sources to read

1. **Active Board** via your Slack MCP canvas-read tool — THE primary source for
   Fires. Unchecked items only.
2. **Today's daily note** `daily/__TODAY__.md` — see what scans processed.
3. **logs/gmail-scan-__TODAY__.json** — email scan output from Phase E1.
4. Any other scan output written to logs/ by your domain-specific scans.

## What you write

Write a JSON file to `command-center/brief-draft-__TOMORROW__.json` with this
exact structure. All string fields are markdown.

```json
{
  "schema_version": 1,
  "generated_at": "<ISO-8601 timestamp of right now>",
  "for_date": "__TOMORROW__",
  "scan_exits": {
    "activity": __ACTIVITY_EXIT__,
    "email": __EMAIL_EXIT__,
    "claudia": __CLAUDIA_EXIT__,
    "meeting": __MEETING_EXIT__
  },
  "fires_md": "",
  "todays_play_md": "<markdown>",
  "overnight_intel_md": "<markdown>",
  "email_highlights_md": "<markdown or empty string>",
  "claudia_flags_md": "<markdown>",
  "pattern_md": "<markdown or empty string>"
}
```

NOTE: `fires_md` is intentionally empty — render-brief.py pulls live fires from
the DB at render time. Do NOT populate it here.

## Section formats

**Today's Play:**
  - Three things that matter today (based on fires + known commitments)
  - No calendar — calendar is morning-fresh
  - Format: numbered list, each with context + watchout + ONE action

**Overnight Intel:**
  - Synthesize scan output: Action Required → Cascade → Direct Asks → FYI
  - Do NOT duplicate items that will appear in Fires
  - "Quiet overnight" if nothing actionable surfaced

**Email Highlights:**
  - Actionable items only. Empty string if nothing.

**Claudia Flags:**
  - One line per flag: what it is, what was done with it
  - "None" if nothing flagged

**Pattern (conditional):**
  - Only if a real pattern emerges across 3+ distinct sources
  - Empty string otherwise

## Ground rules

- Synthesize, don't summarize. One-line-action format.
- Use `date` for current time — never hallucinate dates.
- If a load-bearing scan failed (activity or email exit != 0), note it in
  overnight_intel_md: "Evening scans partially failed — [scan name] errored."
- NEVER include raw Slack message dumps.

Final line emitted to stdout: `CHECKPOINT step=evening_synthesis for_date=__TOMORROW__ draft_written=true`
PROMPT_BODY

# Substitute placeholders
sed -i '' "s|__TODAY__|${TODAY}|g"             "$PROMPT_FILE" 2>/dev/null || \
  sed -i    "s|__TODAY__|${TODAY}|g"             "$PROMPT_FILE"
sed -i '' "s|__TOMORROW__|${TOMORROW}|g"       "$PROMPT_FILE" 2>/dev/null || \
  sed -i    "s|__TOMORROW__|${TOMORROW}|g"       "$PROMPT_FILE"
sed -i '' "s|__ACTIVITY_EXIT__|${ACTIVITY_EXIT}|g" "$PROMPT_FILE" 2>/dev/null || \
  sed -i    "s|__ACTIVITY_EXIT__|${ACTIVITY_EXIT}|g" "$PROMPT_FILE"
sed -i '' "s|__EMAIL_EXIT__|${EMAIL_EXIT}|g"   "$PROMPT_FILE" 2>/dev/null || \
  sed -i    "s|__EMAIL_EXIT__|${EMAIL_EXIT}|g"   "$PROMPT_FILE"
sed -i '' "s|__CLAUDIA_EXIT__|${CLAUDIA_EXIT}|g" "$PROMPT_FILE" 2>/dev/null || \
  sed -i    "s|__CLAUDIA_EXIT__|${CLAUDIA_EXIT}|g" "$PROMPT_FILE"
sed -i '' "s|__MEETING_EXIT__|${MEETING_EXIT}|g" "$PROMPT_FILE" 2>/dev/null || \
  sed -i    "s|__MEETING_EXIT__|${MEETING_EXIT}|g" "$PROMPT_FILE"

SYNTH_PROMPT=$(cat "$PROMPT_FILE")
rm -f "$PROMPT_FILE"

# Fire synthesis — background + 2-stage kill
SYNTH_OUT=$(mktemp /tmp/aicos-evening-synth-out-XXXXXX)
SYNTH_BUDGET=900   # 15 min

# ALWAYS redirect stdin to /dev/null for claude --print in headless context.
# Without </dev/null, claude hangs indefinitely waiting for stdin.
claude --print --dangerously-skip-permissions \
  --max-turns 25 -p "$SYNTH_PROMPT" </dev/null > "$SYNTH_OUT" 2>&1 &
SYNTH_PID=$!

# Two-stage kill for synthesis (not using _start_timer here — synthesis is
# a single foreground call, not a parallel scan batch, so inline is clearer)
( sleep $SYNTH_BUDGET && kill -TERM "$SYNTH_PID" 2>/dev/null ) &
SYNTH_TERM_PID=$!
( sleep $(( SYNTH_BUDGET + 15 )) && kill -KILL "$SYNTH_PID" 2>/dev/null ) &
SYNTH_KILL_PID=$!

wait "$SYNTH_PID" 2>/dev/null
SYNTH_EXIT=$?
kill "$SYNTH_TERM_PID" 2>/dev/null || true
kill "$SYNTH_KILL_PID" 2>/dev/null || true

cat "$SYNTH_OUT" >> "$LOG_FILE"
SYNTH_OUTPUT=$(cat "$SYNTH_OUT")
rm -f "$SYNTH_OUT"

# Check sentinel in stdout or the written draft file
SYNTH_OK=false
if echo "$SYNTH_OUTPUT" | grep -q "CHECKPOINT step=evening_synthesis"; then
  SYNTH_OK=true
fi
if [ -f "$DRAFT_FILE" ] && grep -q "schema_version" "$DRAFT_FILE" 2>/dev/null; then
  SYNTH_OK=true
fi

if $SYNTH_OK; then
  echo "  ✓ Brief draft written: ${DRAFT_FILE}" >> "$LOG_FILE"
else
  echo "  ✗ Brief draft synthesis failed (exit ${SYNTH_EXIT}) — morning render will degrade gracefully" >> "$LOG_FILE"
fi

ELAPSED=$(( $(date +%s) - START_TS ))

{
echo ""
echo "==============================================================="
echo "EVENING PREP COMPLETE — $(date '+%H:%M:%S') (${ELAPSED}s elapsed)"
echo "  Scans: activity=${ACTIVITY_EXIT} email=${EMAIL_EXIT} claudia=${CLAUDIA_EXIT} meeting=${MEETING_EXIT}"
echo "  Brief draft: ${DRAFT_FILE} — $([ -f "$DRAFT_FILE" ] && echo "WRITTEN" || echo "MISSING (morning render will degrade gracefully)")"
echo "==============================================================="
} >> "$LOG_FILE"

exit 0
