#!/bin/bash
# cost-watchdog.sh — External cost circuit breaker for OpenClaw
# Runs via the external-watchdog.sh or standalone via launchd.
# Checks daily API spend against threshold. Writes alert if exceeded.
# This is a NON-AI script — no agent can override it.

set -euo pipefail

# --- Configuration ---
DAILY_THRESHOLD="${OPENCLAW_COST_LIMIT:-50}"  # USD, override via env var
WORKSPACE="$HOME/.openclaw/workspace openrouter"
OPENCLAW_DIR="$HOME/.openclaw"
ALERTS_FILE="${WORKSPACE}/.pending_alerts.json"
COST_STATE_FILE="${OPENCLAW_DIR}/scripts/.cost-state.json"
LOG_FILE="${OPENCLAW_DIR}/scripts/cost-watchdog.log"

NOW=$(date +%s)
TODAY=$(date +%Y-%m-%d)
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE"
}

add_alert() {
  local severity="$1"
  local message="$2"

  # Read or init alerts file
  if [ -f "$ALERTS_FILE" ]; then
    EXISTING=$(cat "$ALERTS_FILE" 2>/dev/null || echo "[]")
  else
    EXISTING="[]"
  fi

  NEW_ALERT="{\"severity\":\"${severity}\",\"message\":\"${message}\",\"timestamp\":\"${TIMESTAMP}\",\"source\":\"cost-watchdog\"}"

  if command -v python3 &>/dev/null; then
    python3 -c "
import json
try:
    existing = json.loads('''${EXISTING}''')
except:
    existing = []
existing.append(json.loads('''${NEW_ALERT}'''))
existing = existing[-50:]
print(json.dumps(existing, indent=2))
" > "$ALERTS_FILE"
  else
    echo "[${NEW_ALERT}]" > "$ALERTS_FILE"
  fi

  log "${severity}: ${message}"
}

# --- Method 1: Check CodexBar cost data ---
CODEXBAR_DIR="${HOME}/.codexbar"
DAILY_SPEND="0"
SPEND_SOURCE="none"

if [ -d "$CODEXBAR_DIR" ]; then
  # codexbar stores cost data — try to extract today's total
  COST_JSON="${CODEXBAR_DIR}/costs.json"
  if [ -f "$COST_JSON" ]; then
    DAILY_SPEND=$(python3 -c "
import json
try:
    data = json.load(open('${COST_JSON}'))
    # Try common codexbar formats
    if isinstance(data, dict):
        today = data.get('${TODAY}', data.get('today', {}))
        if isinstance(today, dict):
            print(today.get('total_usd', today.get('total', 0)))
        elif isinstance(today, (int, float)):
            print(today)
        else:
            print(0)
    else:
        print(0)
except:
    print(0)
" 2>/dev/null || echo "0")
    SPEND_SOURCE="codexbar"
  fi
fi

# --- Method 2: Check OpenClaw's own cost tracking ---
OC_COST_DIR="${OPENCLAW_DIR}/cost-tracking"
if [ "$SPEND_SOURCE" = "none" ] && [ -d "$OC_COST_DIR" ]; then
  COST_FILE="${OC_COST_DIR}/${TODAY}.json"
  if [ -f "$COST_FILE" ]; then
    DAILY_SPEND=$(python3 -c "
import json
try:
    data = json.load(open('${COST_FILE}'))
    print(data.get('total_usd', data.get('total', 0)))
except:
    print(0)
" 2>/dev/null || echo "0")
    SPEND_SOURCE="openclaw-tracking"
  fi
fi

# --- Method 3: Check Anthropic API usage (if API key available) ---
if [ "$SPEND_SOURCE" = "none" ]; then
  # No local cost tracking found — log and exit clean
  log "No cost tracking data found (codexbar or openclaw). Skipping cost check."
  
  # Initialize cost state to track that we ran
  if command -v python3 &>/dev/null; then
    python3 -c "
import json
state = {
    'lastCheck': '${TIMESTAMP}',
    'lastDate': '${TODAY}',
    'dailySpend': 0,
    'source': 'none',
    'threshold': ${DAILY_THRESHOLD},
    'breached': False
}
print(json.dumps(state, indent=2))
" > "$COST_STATE_FILE"
  fi
  exit 0
fi

# --- Evaluate threshold ---
log "Daily spend: \$${DAILY_SPEND} (source: ${SPEND_SOURCE}, threshold: \$${DAILY_THRESHOLD})"

BREACHED=false
if command -v python3 &>/dev/null; then
  BREACHED=$(python3 -c "print('true' if float('${DAILY_SPEND}') > float('${DAILY_THRESHOLD}') else 'false')" 2>/dev/null || echo "false")
fi

if [ "$BREACHED" = "true" ]; then
  add_alert "CRITICAL" "Daily API spend \$${DAILY_SPEND} exceeds \$${DAILY_THRESHOLD} threshold (source: ${SPEND_SOURCE})"
  
  # macOS notification
  osascript -e "display notification \"Daily spend \$${DAILY_SPEND} exceeds \$${DAILY_THRESHOLD} limit\" with title \"🚨 OpenClaw Cost Alert\"" 2>/dev/null || true
  
  log "COST THRESHOLD BREACHED — alert written"
else
  log "Cost within budget (\$${DAILY_SPEND} / \$${DAILY_THRESHOLD})"
fi

# --- Update cost state ---
if command -v python3 &>/dev/null; then
  python3 -c "
import json
state = {
    'lastCheck': '${TIMESTAMP}',
    'lastDate': '${TODAY}',
    'dailySpend': float('${DAILY_SPEND}'),
    'source': '${SPEND_SOURCE}',
    'threshold': float('${DAILY_THRESHOLD}'),
    'breached': ${BREACHED}
}
print(json.dumps(state, indent=2))
" > "$COST_STATE_FILE"
fi

exit 0
