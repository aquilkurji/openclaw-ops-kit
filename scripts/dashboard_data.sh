#!/usr/bin/env bash
# dashboard_data.sh — Collect OpenClaw system data → scripts/dashboard_data.json
# Delegates all work to Python for reliable JSON handling.
set -euo pipefail

# ── Hardened paths (M-3 security fix) ──
# Use absolute paths to prevent PATH manipulation attacks
OPENCLAW="/opt/homebrew/bin/openclaw"
LAUNCHCTL="/bin/launchctl"
PYTHON3="/opt/homebrew/bin/python3"
TAIL="/usr/bin/tail"
ID="/usr/bin/id"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"

# Collect raw data from openclaw CLI
STATUS_RAW=$("$OPENCLAW" status --json 2>/dev/null | grep -v '^\[')
CRON_RAW=$("$OPENCLAW" cron list --json 2>/dev/null | grep -v '^\[')
GW_STATUS_RAW=$("$OPENCLAW" gateway status 2>/dev/null || true)

# Check sentinel LaunchAgent state
SENTINEL_STATE=$("$LAUNCHCTL" print gui/$("$ID" -u)/ai.openclaw.sentinel 2>&1 | grep "state = " | awk '{print $NF}' || echo "unknown")

# Last sentinel alert line
LAST_ALERT=$("$TAIL" -1 $HOME/.openclaw/sentinel/alerts.log 2>/dev/null || echo "")

"$PYTHON3" "$SCRIPT_DIR/_collect_data.py" \
  --script-dir "$SCRIPT_DIR" \
  --sentinel-state "$SENTINEL_STATE" \
  --last-alert "$LAST_ALERT" \
  <<HEREDOC_INPUT
$STATUS_RAW
===CRON_SEPARATOR===
$CRON_RAW
HEREDOC_INPUT
