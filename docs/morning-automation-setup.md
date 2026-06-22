# Morning Automation Setup

This guide covers the recommended **evening-prep + deterministic-render**
architecture for reliable daily brief automation on macOS. It replaces the
legacy "do everything at 6 AM" approach.

See `docs/reliability-gotchas.md` for the failure modes this architecture
was designed to prevent.

---

## Architecture Overview

```
EVENING (~9:30 PM, all 7 days — run-evening-prep.sh)
  Phase E0   : Network wait
  Phase E0.4 : Auth token refresh (keep credentials alive overnight)
  Phase E0.6 : claude CLI readiness gate
  Phase E1   : Parallel LLM scans (Claudia flags, activity, email, meeting commits)
  Phase E1.5 : Commitment reconciliation (auto-close resolved items)
  Phase E2   : Evening synthesis → writes command-center/brief-draft-YYYY-MM-DD.json

MORNING (~6 AM weekdays — run-morning-render.sh)
  Phase 0    : Network wait
  Phase 1    : Calendar pull + Granola import + 1:1 prep (deterministic Python)
  Render     : render-brief.py assembles brief (~30s, zero LLM)
  HTML       : render-daily-html.py → today.html
  Phase 4    : Backup to git remote
```

**KEY INVARIANT:** If the evening job does not run (Mac closed, network down,
power failure), the morning render still ships a valid brief from Active Board
+ calendar + a clear staleness note. The brief ALWAYS ships.

---

## Prerequisites

- macOS (Apple Silicon or Intel)
- Claude Code CLI installed (`claude` on PATH)
- Homebrew at `/opt/homebrew` (Apple Silicon) or `/usr/local` (Intel)
- Python 3.9+ in your project's `.venv`
- Slack MCP configured (for Active Board reads)
- Google ADC configured (for calendar/Gmail)

---

## Step 1 — Test the scripts manually

Before wiring up launchd, verify both scripts run correctly from your terminal:

```bash
# From your project root:
bash scripts/run-evening-prep.sh
# Check: logs/evening-prep.log + command-center/brief-draft-YYYY-MM-DD.json created

bash scripts/run-morning-render.sh
# Check: logs/morning-render.log + daily/YYYY-MM-DD.md updated
```

The morning render should complete in under 60 seconds. If it takes longer,
check for a hung `claude --print` call — it must have `</dev/null` appended
(see `docs/reliability-gotchas.md` §9).

---

## Step 2 — Set up Mac wake times (pmset)

launchd can only fire a job when the Mac is awake. Use `pmset` to schedule
wake events before each job:

```bash
# Wake M-F at 5:55 AM (5 min before morning render at 6:00 AM)
# Wake M-F at 9:25 PM (5 min before evening prep at 9:30 PM)
# NOTE: pmset repeat accepts only ONE schedule per event type on macOS.
# Combining both into a single call is the only reliable way.
sudo pmset repeat \
  wakeorpoweron MTWRF 05:55:00 \
  wakeorpoweron MTWRF 21:25:00
```

Verify both entries appear:

```bash
pmset -g sched
```

**Important:** pmset wakes are momentary — the machine re-sleeps in ~2 minutes
if nothing holds it awake. The scripts use `caffeinate -i -m -s -w $$` at
startup to hold the Mac awake for their duration. Do NOT remove the caffeinate
call from the scripts.

Linux users: replace pmset with a cron job or systemd timer + systemd-inhibit.

---

## Step 3 — Create launchd plists

launchd plists live in `~/Library/LaunchAgents/`. Use `com.<your-username>.*`
as the label prefix (not any other pre-existing or example-specific prefix).

### Evening prep plist

Save as `~/Library/LaunchAgents/com.<user>.evening-prep.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.<user>.evening-prep</string>

  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>/Users/<your-username>/Projects/<your-project>/scripts/run-evening-prep.sh</string>
  </array>

  <!-- PATH REQUIRED: launchd starts with minimal PATH.
       claude, python3 (homebrew), gh — ALL fail silently without this. -->
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/Users/<your-username>/.local/bin</string>
    <key>HOME</key>
    <string>/Users/<your-username></string>
  </dict>

  <!-- M-F at 9:30 PM — all 7 days is fine too for weekend coverage -->
  <key>StartCalendarInterval</key>
  <array>
    <dict>
      <key>Weekday</key><integer>1</integer>
      <key>Hour</key><integer>21</integer>
      <key>Minute</key><integer>30</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>2</integer>
      <key>Hour</key><integer>21</integer>
      <key>Minute</key><integer>30</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>3</integer>
      <key>Hour</key><integer>21</integer>
      <key>Minute</key><integer>30</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>4</integer>
      <key>Hour</key><integer>21</integer>
      <key>Minute</key><integer>30</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>5</integer>
      <key>Hour</key><integer>21</integer>
      <key>Minute</key><integer>30</integer>
    </dict>
  </array>

  <key>StandardOutPath</key>
  <string>/Users/<your-username>/Projects/<your-project>/logs/evening-prep-launchd.log</string>
  <key>StandardErrorPath</key>
  <string>/Users/<your-username>/Projects/<your-project>/logs/evening-prep-launchd.log</string>

  <key>RunAtLoad</key>
  <false/>
</dict>
</plist>
```

### Morning render plist

Save as `~/Library/LaunchAgents/com.<user>.morning-render.plist`:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>com.<user>.morning-render</string>

  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>/Users/<your-username>/Projects/<your-project>/scripts/run-morning-render.sh</string>
  </array>

  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/Users/<your-username>/.local/bin</string>
    <key>HOME</key>
    <string>/Users/<your-username></string>
  </dict>

  <!-- M-F at 6:00 AM -->
  <key>StartCalendarInterval</key>
  <array>
    <dict>
      <key>Weekday</key><integer>1</integer>
      <key>Hour</key><integer>6</integer>
      <key>Minute</key><integer>0</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>2</integer>
      <key>Hour</key><integer>6</integer>
      <key>Minute</key><integer>0</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>3</integer>
      <key>Hour</key><integer>6</integer>
      <key>Minute</key><integer>0</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>4</integer>
      <key>Hour</key><integer>6</integer>
      <key>Minute</key><integer>0</integer>
    </dict>
    <dict>
      <key>Weekday</key><integer>5</integer>
      <key>Hour</key><integer>6</integer>
      <key>Minute</key><integer>0</integer>
    </dict>
  </array>

  <key>StandardOutPath</key>
  <string>/Users/<your-username>/Projects/<your-project>/logs/morning-render-launchd.log</string>
  <key>StandardErrorPath</key>
  <string>/Users/<your-username>/Projects/<your-project>/logs/morning-render-launchd.log</string>

  <key>RunAtLoad</key>
  <false/>
</dict>
</plist>
```

---

## Step 4 — Load the plists

```bash
launchctl load ~/Library/LaunchAgents/com.<user>.evening-prep.plist
launchctl load ~/Library/LaunchAgents/com.<user>.morning-render.plist
```

Verify they loaded:

```bash
launchctl list | grep com.<user>
```

You should see both labels in the output (exit code 0 = not currently running,
which is correct before the first scheduled trigger).

---

## Step 5 — Validate on first run

After the first scheduled run:

1. Check the log for a completion marker:
   ```bash
   grep "EVENING PREP COMPLETE\|MORNING RENDER COMPLETE" \
     logs/evening-prep.log logs/morning-render.log
   ```

2. Check that the brief-draft was written:
   ```bash
   ls -la command-center/brief-draft-*.json | tail -3
   ```

3. Check that the daily note was updated:
   ```bash
   grep "VERIFY:passed\|PHASE_2C_COMPLETE" daily/$(date +%Y-%m-%d).md
   ```

4. If anything is missing, check the launchd log first:
   ```bash
   cat logs/evening-prep-launchd.log
   ```
   Common issue: `command not found` for `claude` or `python3` = PATH not set
   in the plist (see gotcha §8a in `docs/reliability-gotchas.md`).

---

## Optional: Morning watchdog

A morning watchdog that runs at ~8:15 AM can verify the brief was written and
alert you (via a Slack DM or desktop notification) if the morning render failed.

Key requirements for the watchdog script:
- Check that today's daily note exists and has `<!-- VERIFY:passed -->`
- If `claude` CLI is used for alerting, it MUST have `</dev/null` appended
  and PATH must be exported (same launchd rules as above)
- Defer alert if the morning render is still running (check with `pgrep -f run-morning-render.sh`)

See `scripts/morning-watchdog.sh` for the reference implementation.

---

## Migrating from the legacy monolithic approach

The legacy `run-morning-routine.sh` (which does ALL work at 6 AM, including
LLM scans) is kept in the repo as a fallback. If you want to migrate:

1. Keep both plists active during a validation window (1-2 weeks)
2. Watch the logs — both scripts will run. The morning render should be
   dramatically faster and more reliable.
3. Once confident, unload the old morning-routine plist:
   ```bash
   launchctl unload ~/Library/LaunchAgents/com.<user>.morning-routine.plist
   ```

The old approach still works — it's just more fragile for the reasons described
in `docs/reliability-gotchas.md` §6 (cold-start + LLM fragility).
