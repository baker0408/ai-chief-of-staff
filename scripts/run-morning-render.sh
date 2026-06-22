#!/bin/bash
# run-morning-render.sh — deterministic morning brief render.
#
# Runs weekdays at ~6 AM via launchd com.<user>.morning-render.
# See docs/morning-automation-setup.md for the full launchd plist setup.
#
# ─────────────────────────────────────────────────────────────────────────────
# ARCHITECTURE
#
# This is the FAST, DETERMINISTIC half of the evening-prep + morning-render
# split. ALL intelligence-gathering (LLM scans + synthesis) already happened
# last night in run-evening-prep.sh. This job:
#
#   Phase 0:  Network wait (cold-start insurance — Mac just woke from sleep)
#   Phase 1:  Deterministic Python steps: calendar pull + Granola import +
#             external contact tracking + 1:1 prep blocks. These are reliable
#             Python scripts with NO LLM involvement.
#   Render:   render-brief.py assembles the final brief (~30 seconds, zero LLM):
#               (a) last night's brief-draft JSON (Today's Play, Intel, etc.)
#               (b) fresh calendar from Phase 1
#               (c) DB fires (open items, deadlines, stuck items)
#   HTML:     render-daily-html.py → daily/today.html (your browser bookmark)
#   Phase 4:  Backup to git remote.
#
# DEGRADED MODE (if evening draft is missing):
#   render-brief.py falls back to Active Board + calendar + a clear staleness
#   note. The brief ALWAYS ships. Missing evening draft = slightly less intel,
#   NEVER a failure or a blocked morning.
#
# ─────────────────────────────────────────────────────────────────────────────
# CEILING: NOT ADDED intentionally.
# This job is ~30-60 seconds deterministic. Adding a ceiling would introduce
# the SIGTERM-deferral bug risk with no benefit. The morning watchdog (if you
# run one) is the backstop for stuck jobs.
# ─────────────────────────────────────────────────────────────────────────────
#
# RELIABILITY PRIMITIVES IN USE (see docs/reliability-gotchas.md for details):
#   - Lockfile: mkdir-atomic + kill -0 liveness + age backstop
#   - set +e / set -e wrapping around every phase call (never let a failed
#     phase block downstream phases — brief always ships)
#   - No LLM on critical path → no stdin-redirect issue
#   - PATH exported explicitly (Iron Law 3)

set -uo pipefail

export HOME="${HOME:-$HOME}"
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:${HOME}/.local/bin"

# Optional API keys — load from macOS Keychain if available.
# Replace "aicos" with your keychain service name.
if command -v security >/dev/null 2>&1; then
  export PINECONE_API_KEY=$(security find-generic-password -a "aicos" -s "PINECONE_API_KEY" -w 2>/dev/null || echo "")
  export GEMINI_API_KEY=$(security find-generic-password -a "aicos"  -s "GEMINI_API_KEY"  -w 2>/dev/null || echo "")
fi

PROJECT_DIR="${PROJECT_DIR:-$(cd "$(dirname "$0")/.." && pwd)}"
LOG_FILE="${PROJECT_DIR}/logs/morning-render.log"
TODAY=$(date +%Y-%m-%d)
DAILY_NOTE="${PROJECT_DIR}/daily/${TODAY}.md"

mkdir -p "${PROJECT_DIR}/logs"
cd "$PROJECT_DIR"

# ─────────────────────────────────────────────────────────────────────────────
# LOG ROTATION
# ─────────────────────────────────────────────────────────────────────────────
if [ -f "$LOG_FILE" ] && [ "$(wc -l < "$LOG_FILE")" -gt 2500 ]; then
    tail -2000 "$LOG_FILE" > "${LOG_FILE}.tmp" && mv "${LOG_FILE}.tmp" "$LOG_FILE"
fi

{
echo ""
echo "==============================================================="
echo "MORNING RENDER — ${TODAY}"
echo "Started: $(date '+%Y-%m-%d %H:%M:%S')"
echo "==============================================================="
echo ""
} >> "$LOG_FILE"

# ─────────────────────────────────────────────────────────────────────────────
# LOCKFILE GUARD
#
# See run-evening-prep.sh for the full rationale. Key points:
#   - mkdir atomicity prevents two concurrent renders from both writing the brief
#   - Stale threshold: 1800s (30 min) — this job completes in ~60s, so any
#     lock older than 30 min is definitionally stale
#   - kill -0 $PID checks liveness without sending a real signal
# ─────────────────────────────────────────────────────────────────────────────
LOCK_DIR="${PROJECT_DIR}/logs/.morning-render.lock"
LOCK_STALE_MAX=1800

_acquire_lock() {
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    local LOCK_PID LOCK_TS LOCK_AGE
    LOCK_PID=$(cat "${LOCK_DIR}/pid" 2>/dev/null || echo "")
    LOCK_TS=$(cat "${LOCK_DIR}/created_ts" 2>/dev/null || echo 0)
    LOCK_AGE=$(( $(date +%s) - LOCK_TS ))

    if [ "$LOCK_AGE" -gt "$LOCK_STALE_MAX" ]; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') stale morning-render lock (age ${LOCK_AGE}s) — clearing" >> "$LOG_FILE"
      rm -rf "$LOCK_DIR"
      mkdir "$LOCK_DIR" 2>/dev/null || return 1
      echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"; return 0
    fi
    if ! [[ "${LOCK_PID:-}" =~ ^[0-9]+$ ]] || ! kill -0 "$LOCK_PID" 2>/dev/null; then
      echo "$(date '+%Y-%m-%d %H:%M:%S') stale morning-render lock (dead PID) — clearing" >> "$LOG_FILE"
      rm -rf "$LOCK_DIR"
      mkdir "$LOCK_DIR" 2>/dev/null || return 1
      echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"; return 0
    fi
    echo "$(date '+%Y-%m-%d %H:%M:%S') morning-render already running — exiting" >> "$LOG_FILE"
    return 1
  fi
  echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"
  return 0
}

if ! _acquire_lock; then
  exit 0
fi

cleanup() {
  rm -rf "$LOCK_DIR"
}
trap cleanup EXIT INT TERM

START_TS=$(date +%s)

# ─────────────────────────────────────────────────────────────────────────────
# PHASE 0: Network wait
# Phase 1 makes network calls (Google Calendar ADC, etc.). Even though the
# brief will ship regardless, we try to wait so calendar is fresh.
# ─────────────────────────────────────────────────────────────────────────────
echo "▸ Phase 0: Network wait..." >> "$LOG_FILE"
set +e
bash scripts/wait-for-network.sh >> "$LOG_FILE" 2>&1
NETWORK_EXIT=$?
set -e
if [ "$NETWORK_EXIT" -ne 0 ]; then
  echo "  ⚠ Network wait timed out — Phase 1 may have partial failures" >> "$LOG_FILE"
else
  echo "  ✓ Network ready" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────────────────
# PHASE 1: Deterministic bash/python steps
#
# Calendar pull + Granola import + external contact tracking + 1:1 prep.
# These call Python scripts with NO LLM involvement. They write the schedule,
# Granola meeting sections, and 1:1 prep blocks into the daily note.
# Phase 1 failure is non-fatal — the render continues with whatever exists.
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase 1: Automated steps (calendar, Granola, 1:1 prep)..." >> "$LOG_FILE"

set +e
bash scripts/morning-routine.sh >> "$LOG_FILE" 2>&1
PHASE1_EXIT=$?
set -e

if [ "$PHASE1_EXIT" -ne 0 ]; then
  echo "  ⚠ Phase 1 exited ${PHASE1_EXIT} — continuing to render (calendar may be partial)" >> "$LOG_FILE"
else
  echo "  ✓ Phase 1 complete" >> "$LOG_FILE"
fi

# 1:1 prep for today's directs (non-fatal)
if [ -f "scripts/prep-1on1s-today.sh" ]; then
  set +e
  bash scripts/prep-1on1s-today.sh >> "$LOG_FILE" 2>&1
  set -e
fi

# ─────────────────────────────────────────────────────────────────────────────
# RENDER: Deterministic brief assembly (~30 seconds, zero LLM)
#
# render-brief.py reads:
#   (a) command-center/brief-draft-TODAY.json  — last night's synthesized intel
#   (b) daily/TODAY.md                         — Phase 1's calendar/Granola output
#   (c) DB fires (open items, deadlines, resurfaced, resolved)
#
# KEY SAFETY PROPERTY: if brief-draft-TODAY.json is missing, render-brief.py
# degrades gracefully: brief ships with calendar + Active Board + a clear banner
# noting "intel from [last draft date] or unavailable." Never errors out.
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Render: assembling brief from evening draft + fresh calendar..." >> "$LOG_FILE"

BEFORE_MTIME=$(stat -f %m "$DAILY_NOTE" 2>/dev/null || stat -c %Y "$DAILY_NOTE" 2>/dev/null || echo 0)

DRAFT_FILE="${PROJECT_DIR}/command-center/brief-draft-${TODAY}.json"
if [ -f "$DRAFT_FILE" ]; then
  echo "  ✓ Evening draft found: ${DRAFT_FILE}" >> "$LOG_FILE"
else
  echo "  ⚠ No evening draft for ${TODAY} — render will use Active Board + calendar fallback" >> "$LOG_FILE"
fi

PYTHON_BIN="${PROJECT_DIR}/.venv/bin/python3"
if [ ! -x "$PYTHON_BIN" ]; then
  PYTHON_BIN=$(command -v python3 || echo "/usr/bin/python3")
fi

set +e
"$PYTHON_BIN" scripts/render-brief.py \
  --mode morning \
  --draft "${DRAFT_FILE}" \
  --output "${DAILY_NOTE}" \
  >> "$LOG_FILE" 2>&1
RENDER_EXIT=$?
set -e

if [ "$RENDER_EXIT" -ne 0 ]; then
  echo "  ✗ render-brief.py exited ${RENDER_EXIT}" >> "$LOG_FILE"
  # Fallback: write a degraded brief so the user always gets something
  if [ -f "scripts/write-degraded-brief.sh" ]; then
    bash scripts/write-degraded-brief.sh "render failure (exit ${RENDER_EXIT})" >> "$LOG_FILE" 2>&1 || true
  fi
else
  echo "  ✓ render-brief.py complete" >> "$LOG_FILE"
fi

# Verify the artifact was actually updated
AFTER_MTIME=$(stat -f %m "$DAILY_NOTE" 2>/dev/null || stat -c %Y "$DAILY_NOTE" 2>/dev/null || echo 0)
if [ "$AFTER_MTIME" -gt "$BEFORE_MTIME" ]; then
  echo "  ✓ Daily note updated" >> "$LOG_FILE"
else
  echo "  ⚠ Daily note mtime unchanged — render may not have written" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────────────────
# HTML render → today.html
# Tries venv python first, falls back to system python3.
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Rendering HTML brief..." >> "$LOG_FILE"
if [ -f "scripts/render-daily-html.py" ]; then
  set +e
  "$PYTHON_BIN" scripts/render-daily-html.py "$TODAY" >> "$LOG_FILE" 2>&1 || \
    /usr/bin/python3 scripts/render-daily-html.py "$TODAY" >> "$LOG_FILE" 2>&1 || \
    echo "  ⚠ HTML render failed — markdown brief still available" >> "$LOG_FILE"
  set -e
fi

# ─────────────────────────────────────────────────────────────────────────────
# Phase 4: Backup to git remote
# ─────────────────────────────────────────────────────────────────────────────
echo "" >> "$LOG_FILE"
echo "▸ Phase 4: Backing up to git remote..." >> "$LOG_FILE"
if [ -f "scripts/backup-to-github.sh" ]; then
  set +e
  bash scripts/backup-to-github.sh "morning-render $(date +%Y-%m-%d)" >> "$LOG_FILE" 2>&1 || \
    echo "  (backup had issues, non-fatal)" >> "$LOG_FILE"
  set -e
fi

ELAPSED=$(( $(date +%s) - START_TS ))

{
echo ""
echo "==============================================================="
if [ "${RENDER_EXIT:-1}" -eq 0 ]; then
  echo "MORNING RENDER COMPLETE ✓ — $(date '+%H:%M:%S') (${ELAPSED}s elapsed)"
else
  echo "MORNING RENDER DEGRADED — $(date '+%H:%M:%S') (${ELAPSED}s elapsed)"
  echo "  Render exit: ${RENDER_EXIT:-?} — degraded brief written"
fi
echo "==============================================================="
} >> "$LOG_FILE"

exit 0
