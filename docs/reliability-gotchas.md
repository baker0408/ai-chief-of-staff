# Reliability Gotchas — Hard-Won Lessons

This document captures the failure modes we hit building the morning automation
and evening-prep architecture. Each entry is a real bug, the root cause, and the
fix pattern. Pure engineering — no domain-specific details.

---

## 1. macOS has no `timeout` binary

**Symptom:** Your script uses `timeout 30 some_command` and fails immediately
with `command not found: timeout`. macOS ships without the GNU `timeout` utility.

**Root cause:** `timeout` is a GNU coreutils command. macOS ships BSD tools.
`brew install coreutils` installs it as `gtimeout`, but you can't depend on
Homebrew being present or in PATH in launchd context.

**Fix — background-PID pattern:**

```bash
some_command & CMD_PID=$!
( sleep 30 && kill -TERM "$CMD_PID" 2>/dev/null ) &
WATCHDOG_PID=$!
wait "$CMD_PID" 2>/dev/null
EXIT=$?
kill "$WATCHDOG_PID" 2>/dev/null || true
```

Or use the two-stage kill (SIGTERM then SIGKILL 15s later) from
`run-evening-prep.sh`'s `_start_timer` function for cleaner cleanup.

Linux users: `timeout N command` works directly.

---

## 2. `kill -TERM $PPID` from a child is DEFERRED — use an external watcher

**Symptom:** You set a wall-clock ceiling with a background subshell that does
`kill -TERM $PPID`. The ceiling never fires. The parent script runs way past
the budget.

**Root cause:** When bash is running a synchronous foreground child (e.g.,
`claude --print ...`), SIGTERM sent to the parent bash process is DEFERRED.
The signal queues but never delivers until the foreground child exits. If
that child is hung, SIGTERM never lands. The ceiling effectively does nothing.

**Fix — external watcher with `kill -KILL -$PGID`:**

Capture the process group ID (PGID) at script start. Launch a background
watcher that sleeps N seconds then does `kill -KILL -$PGID`. SIGKILL:
- Cannot be deferred, ignored, or caught
- Delivers to the entire process group — the hung child is also killed
- Is immediate — no waiting for the foreground child to finish

```bash
OWN_PGID=$(ps -o pgid= -p $$ 2>/dev/null | tr -d ' ')
OWN_PGID="${OWN_PGID:-$$}"

(
  sleep $CEILING_SECS
  echo "CEILING HIT — killing process group ${OWN_PGID}"
  kill -KILL -"$OWN_PGID" 2>/dev/null || true
) &
CEILING_WATCHER_PID=$!

# Register cleanup so the watcher is killed when the script exits normally
cleanup() { kill "${CEILING_WATCHER_PID}" 2>/dev/null || true; }
trap cleanup EXIT INT TERM
```

The watcher runs as a completely independent background subshell, not a child
of the main bash loop that could inherit the deferral problem.

---

## 3. `$()` blocks on backgrounded jobs that inherit the capture pipe

**Symptom:** `VAR=$(_start_timer ...)` takes 20 minutes to return. The first
scan launch appears to hang. Subsequent scans never start.

**Root cause:** `( sleep N && kill ... ) &` backgrounded INSIDE a `$()` command
substitution inherits the stdout pipe of the `$()`. Command substitution does
not return until that pipe reaches EOF. A `sleep 1200` process holds that pipe
open for the full 20 minutes. The `$()` blocks until the sleep exits.

This is particularly nasty because it looks like the scan itself is running —
the background sleep appears as a child process, and `wait` on the scan PID
returns nothing because the scan process hasn't started yet.

**Fix:** Redirect the backgrounded timer subshells to `/dev/null` before
backgrounding:

```bash
_start_timer() {
  local scan_pid=$1 budget=$2

  # >/dev/null 2>&1 & detaches the timer from the enclosing $() pipe.
  # Without this, the sleep holds the pipe open and $() blocks for the budget.
  ( sleep "$budget" && kill -TERM "$scan_pid" 2>/dev/null ) >/dev/null 2>&1 &
  local term_timer=$!
  ( sleep $(( budget + 15 )) && kill -KILL "$scan_pid" 2>/dev/null ) >/dev/null 2>&1 &
  local kill_timer=$!

  echo "$term_timer"   # return the timer PID for later cleanup
}
```

---

## 4. Multiple bare `trap ... EXIT` statements clobber each other

**Symptom:** Your lockfile is not cleaned up on exit. Or your cleanup function
runs but your secondary handler doesn't. One trap fires, the other is silently
overwritten.

**Root cause:** Each `trap COMMAND SIGNAL` call REPLACES the previous handler
for that signal. The last `trap` wins. If you have:

```bash
trap "rm -rf $LOCK_DIR" EXIT
# ... later ...
trap "kill $WATCHER_PID 2>/dev/null" EXIT   # REPLACES the first trap
```

The lockfile cleanup never runs.

**Fix:** Consolidate all EXIT cleanup into one function, registered once:

```bash
cleanup() {
  kill "${CEILING_WATCHER_PID:-}" 2>/dev/null || true
  rm -rf "$LOCK_DIR"
  rm -f "$TEMP_FILE"
}
trap cleanup EXIT INT TERM
```

---

## 5. Stale lockfile from a crashed run blocks all future runs

**Symptom:** After a crash (power loss, SIGKILL, OOM), the lockfile remains.
Every subsequent run exits immediately with "already running." The job never
runs again until you manually delete the lock.

**Root cause:** Checking only for lockfile existence is insufficient. A crashed
process cannot clean up its own lock.

**Fix — two-signal liveness check + age backstop:**

```bash
_acquire_lock() {
  if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    LOCK_PID=$(cat "${LOCK_DIR}/pid" 2>/dev/null || echo "")
    LOCK_TS=$(cat "${LOCK_DIR}/created_ts" 2>/dev/null || echo 0)
    LOCK_AGE=$(( $(date +%s) - LOCK_TS ))

    # Signal 1: age backstop — any lock older than max possible runtime is stale
    if [ "$LOCK_AGE" -gt "$LOCK_STALE_MAX" ]; then
      rm -rf "$LOCK_DIR" && mkdir "$LOCK_DIR" || return 1
      echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"
      return 0
    fi

    # Signal 2: PID liveness — kill -0 checks existence, sends no signal
    if ! [[ "${LOCK_PID:-}" =~ ^[0-9]+$ ]] || ! kill -0 "$LOCK_PID" 2>/dev/null; then
      rm -rf "$LOCK_DIR" && mkdir "$LOCK_DIR" || return 1
      echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"
      return 0
    fi

    return 1   # legitimately running — exit
  fi
  echo $$ > "${LOCK_DIR}/pid"; date +%s > "${LOCK_DIR}/created_ts"
  return 0
}
```

Always use `mkdir` atomicity (not `[ -f lock ] && ...`) — mkdir is atomic on
POSIX filesystems. `[ -f ]` check + create has a TOCTOU race.

---

## 6. Doing fragile LLM work at 6 AM cold-start is the root fragility

**Symptom:** The morning routine works fine in testing but silently fails in
production — missing brief, wrong dates, partial scan output, gateway timeouts.
Failures cluster on Mondays (longest cold-start gap after a weekend).

**Root cause:** The scheduled 6 AM window stacks multiple fragility sources:
- Machine just woke from sleep — network may not be up yet
- OAuth tokens may have expired over the weekend (Fri 11 PM → Mon 6 AM = 55h)
- The AI gateway (sfproxy or similar corporate proxy) is cold
- The brief is the DELIVERABLE — a failure here is immediately visible

Running heavy LLM work on a cold machine at the time when the deliverable is
needed is asking for time-pressure failures.

**Fix — split into evening prep + deterministic morning render:**

```
EVENING (~9:30 PM, all 7 days):
  run-evening-prep.sh
  - Machine is warm, been awake all day
  - Tokens valid (refreshed at start of this job)
  - No time pressure — scans can take as long as needed
  - Writes brief-draft-YYYY-MM-DD.json with synthesized intel

MORNING (~6 AM weekdays):
  run-morning-render.sh
  - ~30-60 seconds, ZERO LLM on critical path
  - Reads last night's draft + fresh calendar + DB
  - If draft is missing: falls back gracefully, brief still ships
```

The key invariant: the morning render ALWAYS ships a valid brief regardless of
whether the evening job ran. Missing draft = staleness note, not a failure.

---

## 7. "Config presence ≠ execution"

**Symptom:** A scan is documented in your config file. You assume it runs.
Months later you discover it was never wired up and the output was silently missing.

**Root cause:** A JSON config entry describing what SHOULD happen is not the
same as a script that reads it and EXECUTES it.

**Fix:** For every config entry or standing order:
- Grep your `scripts/` directory for the consuming caller
- If no caller exists, the scan does not run
- Test with: `bash scripts/the-scan.sh` — does it actually fire?

Common gap: a scan script exists AND is documented AND the config mentions it,
but the orchestrator script (morning routine, evening prep) does not call it.

---

## 8. launchd: minimal PATH, momentary wake, single pmset pair

**Three separate gotchas that all present as silent failures in launchd:**

### 8a. Minimal PATH

launchd jobs start with a minimal PATH: `/usr/bin:/bin:/usr/sbin:/sbin`. Your
shell tools (`claude`, `python3` from Homebrew, `gh`, `sf`) are all in
`/opt/homebrew/bin` or similar — invisible to launchd.

**Fix:** Declare PATH explicitly in every plist:

```xml
<key>EnvironmentVariables</key>
<dict>
  <key>PATH</key>
  <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
</dict>
```

Or export PATH explicitly at the top of every script called from launchd:

```bash
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
```

### 8b. pmset wake is momentary

`sudo pmset repeat wakeorpoweron MTWRFSU 05:15:00` wakes the machine, but the
wake is momentary — the machine re-sleeps within ~2 minutes if nothing holds
it awake.

**Fix:** Use `caffeinate -i -m -s -w $$` at the TOP of your script, before any
work. `-w $$` means caffeinate exits when this process exits, so it auto-cleans.

```bash
caffeinate -i -m -s -w $$ &
```

macOS-specific. Linux users: `systemd-inhibit --what=sleep:handle-lid-switch`
achieves a similar effect.

### 8c. pmset repeat only supports ONE repeating schedule per event type

If you call `pmset repeat` twice for the same event type (e.g., two different
`wakeorpoweron` schedules), the second call REPLACES the first. Your first
wake time silently disappears.

**Fix:** Use a single `pmset repeat` call with a weekday mask:

```bash
# Wake M-F at 5:15 AM, M-F at 9:25 PM — combine into one call with two entries
sudo pmset repeat wakeorpoweron MTWRF 05:15:00 wakeorpoweron MTWRF 21:25:00
```

Verify with `pmset -g sched` that both entries appear.

---

## 9. `claude --print` headless hangs without `</dev/null`

**Symptom:** Script works interactively. In launchd (or any non-interactive
context — cron, CI, SSH without a TTY), the script hangs indefinitely. No
output, no error, no exit.

**Root cause:** The Claude CLI in `--print` mode reads from stdin. In a
non-interactive context, stdin is an empty pipe — the CLI waits forever for
input that never arrives.

**Fix:** Always redirect stdin to `/dev/null` on every `claude --print` call:

```bash
# WRONG — hangs in launchd, cron, any non-interactive context
claude --print -p "do the thing"

# CORRECT — always
claude --print -p "do the thing" </dev/null
```

This applies to every invocation, in every script, with no exceptions.

---

## 10. Testing gap: unit tests pass, real pipeline fails

**Symptom:** You test each scan script individually and it works. You test the
morning routine with a sleep stub and it passes. In production the pipeline
fails in a way your tests never caught.

**Root cause:** Unit tests that replace sleep (or other timing-sensitive
operations) with stubs don't exercise the actual failure modes:
- The `$()` pipe-blocking bug only manifests with real sleep calls
- The caffeinate/wake race only manifests on a real cold-start machine
- The `kill -TERM $PPID` deferral only manifests with a real hung claude CLI
  call (not a stub that returns immediately)

**Fix:** Always run the full end-to-end pipeline at least once in the actual
production environment before declaring it done. Specifically:
- Let it run at the actual scheduled time with the actual launchd trigger
- Verify the output artifact (brief was written, log has the completion sentinel)
- Check the log for unexpected gaps or truncations

"It worked in testing" is not evidence that it works from launchd at 6 AM.

---

## 11. macOS `sed -i` requires an argument after `-i`

**Symptom:** `sed -i 's/foo/bar/' file` works on Linux, fails on macOS with
`sed: 1: "file": command c expects \\text`.

**Root cause:** BSD sed (macOS) requires a backup-file extension argument after
`-i`. The GNU sed `sed -i` with no argument is a GNU extension.

**Fix — portable in-place sed:**

```bash
# macOS: requires an argument (empty string = no backup)
sed -i '' 's/foo/bar/' file

# Linux: no argument
sed -i 's/foo/bar/' file

# Portable (works on both):
sed -i '' 's/foo/bar/' file 2>/dev/null || sed -i 's/foo/bar/' file
```

---

## 12. BSD `mktemp` does not expand `XXXXXX` followed by a suffix

**Symptom:** `TMP=$(mktemp /tmp/foo.XXXXXX.json)` creates a file literally
named `/tmp/foo.XXXXXX.json` (the X's are not expanded). All subsequent code
that expects a unique filename is writing to the same literal path.

**Root cause:** GNU mktemp supports `mktemp /tmp/foo.XXXXXX.json`. BSD mktemp
(macOS) does NOT — it only expands XXXXXX when it is the SUFFIX of the template,
not when followed by an extension.

**Fix:**

```bash
# WRONG — literal "/tmp/foo.XXXXXX.json" on macOS
TMP=$(mktemp /tmp/foo.XXXXXX.json)

# CORRECT — no extension on the template
TMP=$(mktemp /tmp/foo-XXXXXX)
# If you actually need the extension:
mv "$TMP" "${TMP}.json"
TMP="${TMP}.json"
```
