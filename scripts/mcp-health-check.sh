#!/bin/bash
# mcp-health-check.sh — probe each critical MCP WITHOUT burning a claude call.
#
# WHY NON-LLM:
# The naive approach is `claude --print --max-turns N "call tool X"` to test
# each MCP. This is wasteful and fragile:
#   - Each claude CLI invocation costs 60-120s of startup overhead
#   - The gateway itself may be cold (exactly the condition being tested)
#   - `--max-turns 3` for 3 MCPs = 1 turn per MCP on a good day, 0 for MCPs
#     2 and 3 on any retry — you get false failures every run
#   - The check can hang if the gateway is unresponsive
#
# CORRECT APPROACH: direct non-LLM probes per MCP:
#   Slack MCP    — Slack REST API: GET /api/auth.test with the bot token
#   CRM CLI      — your CRM's CLI: display current org / verify auth
#   Google/Gmail — gcloud CLI: application-default credentials are valid if
#                  `gcloud auth application-default print-access-token` exits 0
#
# SKIP vs FAIL: if a tool is not installed or not configured, mark it SKIP
# (non-fatal) rather than FAIL. The MCP may still work; we just can't probe it
# headlessly without the CLI tool being present.
#
# macOS NOTE: macOS has no `timeout` binary. To implement a timeout in bash on
# macOS, use the background-PID pattern:
#   some_command & PID=$!
#   sleep N & SLEEP_PID=$!
#   wait -n $PID $SLEEP_PID    # returns when EITHER exits
#   kill $PID $SLEEP_PID 2>/dev/null || true
# This is the same pattern used in _start_timer in run-evening-prep.sh.
# Linux users: `timeout N some_command` works directly.
#
# Exit 0 = all probed MCPs healthy (or SKIP).
# Exit 1 = at least one MCP returned a hard FAIL.
#
# Usage: bash scripts/mcp-health-check.sh
# Output: logs/mcp-health.log + CHECKPOINT line to stdout

set -u
cd "$(dirname "$0")/.." || exit 1

TODAY=$(date +%Y-%m-%d)
LOG_FILE="logs/mcp-health.log"
mkdir -p logs

echo "" >> "$LOG_FILE"
echo "=== MCP Health Check — $(date '+%Y-%m-%d %H:%M:%S') ===" >> "$LOG_FILE"

SLACK_STATUS="SKIP"
CRM_STATUS="SKIP"
GMAIL_STATUS="SKIP"

# ─────────────────────────────────────────────────────────────────
# Probe 1: Slack
# Reads the bot token from your keychain or an .env file, then hits
# the cheapest Slack REST endpoint (/api/auth.test).
# Replace "aicos" with your keychain service name, or set SLACK_BOT_TOKEN
# directly in your environment.
# ─────────────────────────────────────────────────────────────────
SLACK_TOKEN=""
if command -v security >/dev/null 2>&1; then
  SLACK_TOKEN=$(security find-generic-password -a "aicos" -s "SLACK_BOT_TOKEN" -w 2>/dev/null || echo "")
fi
if [ -z "$SLACK_TOKEN" ]; then
  # Fallback: read from an env file. Set MCP_ENV_FILE to wherever your MCP
  # plugin stores its tokens (varies by company/tooling); defaults to a
  # generic per-user config path.
  MCP_ENV_FILE="${MCP_ENV_FILE:-$HOME/.config/aicos/.env}"
  if [ -f "$MCP_ENV_FILE" ]; then
    SLACK_TOKEN=$(grep -oP 'SLACK_BOT_TOKEN=\K[^\s]+' "$MCP_ENV_FILE" 2>/dev/null || echo "")
  fi
fi
# Also accept env var if set directly
SLACK_TOKEN="${SLACK_TOKEN:-${SLACK_BOT_TOKEN:-}}"

if [ -n "$SLACK_TOKEN" ]; then
  SLACK_RESP=$(curl -sf --max-time 10 \
    -H "Authorization: Bearer $SLACK_TOKEN" \
    "https://slack.com/api/auth.test" 2>/dev/null || echo "")
  if echo "$SLACK_RESP" | grep -q '"ok":true'; then
    SLACK_STATUS="PASS"
  elif echo "$SLACK_RESP" | grep -q '"ok":false'; then
    SLACK_ERR=$(echo "$SLACK_RESP" | grep -oP '"error":"\K[^"]+' 2>/dev/null || echo "unknown")
    SLACK_STATUS="FAIL:${SLACK_ERR}"
  else
    SLACK_STATUS="FAIL:no_response"
  fi
  echo "  slack: $SLACK_STATUS" >> "$LOG_FILE"
else
  echo "  slack: SKIP (no SLACK_BOT_TOKEN found)" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────
# Probe 2: CRM CLI
# Generic placeholder. Implement for your CRM:
#   - Any CRM with a CLI: run the auth-check command, e.g. `<crm-cli> org display --json`
#   - Target: a command that exits 0 when authenticated, non-zero when expired/invalid
#   - Non-destructive: read-only or auth-only calls only
#
# The probe command should:
#   - Exit 0 on success (authenticated + org accessible)
#   - Exit non-zero on auth failure / expired credentials
#   - Be non-destructive (read-only or just auth check)
# ─────────────────────────────────────────────────────────────────
CRM_BIN=""
CRM_BIN=$(command -v sf 2>/dev/null || \
          command -v hubspot 2>/dev/null || \
          command -v crm 2>/dev/null || echo "")

if [ -n "$CRM_BIN" ]; then
  # Generic CRM CLI auth check. Customize for your CRM.
  # Replace `org display --json` with your CRM CLI's auth verify command.
  CRM_OUT=$("$CRM_BIN" org display --json 2>&1 || echo "")
  if echo "$CRM_OUT" | grep -qE '"status":\s*0'; then
    CRM_STATUS="PASS"
  elif echo "$CRM_OUT" | grep -qiE "expired|invalid|not authenticated|INVALID_SESSION"; then
    CRM_STATUS="FAIL:auth"
  elif echo "$CRM_OUT" | grep -q '"status":'; then
    CRM_STATUS="FAIL:error"
  else
    # CRM CLI found but returned unexpected output — skip rather than false FAIL
    CRM_STATUS="SKIP"
  fi
  echo "  crm: $CRM_STATUS" >> "$LOG_FILE"
else
  echo "  crm: SKIP (no CRM CLI found in PATH)" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────
# Probe 3: Gmail / Google Workspace — ADC token validity
# Uses gcloud application-default credentials. Works for any Google API
# (Gmail, Calendar, Drive) configured via ADC.
# ─────────────────────────────────────────────────────────────────
GCLOUD_BIN=$(command -v gcloud 2>/dev/null || echo "")
if [ -n "$GCLOUD_BIN" ]; then
  GCLOUD_OUT=$("$GCLOUD_BIN" auth application-default print-access-token 2>&1 || echo "")
  if echo "$GCLOUD_OUT" | grep -qE "^ya29\.|^eyJ"; then
    GMAIL_STATUS="PASS"
  elif echo "$GCLOUD_OUT" | grep -qiE "error|invalid|expired|not found"; then
    GMAIL_STATUS="FAIL:auth"
  else
    GMAIL_STATUS="FAIL:no_token"
  fi
  echo "  gmail/gws: $GMAIL_STATUS" >> "$LOG_FILE"
else
  echo "  gmail/gws: SKIP (gcloud not found in PATH)" >> "$LOG_FILE"
fi

# ─────────────────────────────────────────────────────────────────
# Evaluate results
# ─────────────────────────────────────────────────────────────────
FAILURES=0
FAIL_LIST=""
for pair in "slack:$SLACK_STATUS" "crm:$CRM_STATUS" "gmail:$GMAIL_STATUS"; do
  name="${pair%%:*}"; status="${pair##*:}"
  if echo "$status" | grep -q "^FAIL"; then
    FAILURES=$(( FAILURES + 1 ))
    FAIL_LIST="${FAIL_LIST} ${name}=${status}"
  fi
done

echo "CHECKPOINT step=mcp_health slack=$SLACK_STATUS crm=$CRM_STATUS gmail=$GMAIL_STATUS"

if [ "$FAILURES" -gt 0 ]; then
  echo "MCP HEALTH FAILURES:${FAIL_LIST}" | tee -a "$LOG_FILE"
  exit 1
fi

exit 0
