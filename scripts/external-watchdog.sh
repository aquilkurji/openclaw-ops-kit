#!/bin/bash
# external-watchdog.sh — Non-AI external watchdog for OpenClaw
# Runs via launchd every 5 minutes. Completely outside agent control.
# Checks: gateway health, config integrity, cost sanity, heartbeat freshness.
# Writes alerts to .pending_alerts.json if issues found.

set -euo pipefail

# --- Configuration ---
GATEWAY_URL="http://127.0.0.1:18789/health"
WORKSPACE="$HOME/.openclaw/workspace openrouter"
OPENCLAW_DIR="$HOME/.openclaw"
ALERTS_FILE="${WORKSPACE}/.pending_alerts.json"
CHECKSUMS_FILE="${OPENCLAW_DIR}/scripts/.config-checksums.sha256"
HEARTBEAT_FILE="${WORKSPACE}/memory/heartbeat-state.json"
HEARTBEAT_MAX_AGE_SECONDS=7200  # 2 hours — alert if no heartbeat update
LOG_FILE="${OPENCLAW_DIR}/scripts/watchdog.log"

# Files to integrity-check
CONFIG_FILES=(
  "${OPENCLAW_DIR}/openclaw.json"
  "${WORKSPACE}/SOUL.md"
  "${WORKSPACE}/AGENTS.md"
  "${WORKSPACE}/GATES.md"
)

ALERTS=()
NOW=$(date +%s)
TIMESTAMP=$(date -u +"%Y-%m-%dT%H:%M:%SZ")

log() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE"
}

add_alert() {
  local severity="$1"
  local message="$2"
  ALERTS+=("{\"severity\":\"${severity}\",\"message\":\"${message}\",\"timestamp\":\"${TIMESTAMP}\",\"source\":\"external-watchdog\"}")
  log "${severity}: ${message}"
}

# --- Check 1: Gateway Health ---
HTTP_CODE=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "$GATEWAY_URL" 2>/dev/null || echo "000")
if [ "$HTTP_CODE" != "200" ]; then
  add_alert "CRITICAL" "Gateway health check failed (HTTP ${HTTP_CODE})"
else
  log "Gateway OK (HTTP 200)"
fi

# --- Check 2: Config File Integrity ---
if [ -f "$CHECKSUMS_FILE" ]; then
  # Compare current checksums against stored baseline
  CHECKSUM_FAIL=0
  while IFS='  ' read -r expected_hash filepath; do
    if [ -f "$filepath" ]; then
      current_hash=$(shasum -a 256 "$filepath" | awk '{print $1}')
      if [ "$current_hash" != "$expected_hash" ]; then
        add_alert "WARNING" "Config file modified: ${filepath##*/}"
        CHECKSUM_FAIL=1
      fi
    else
      add_alert "WARNING" "Config file missing: ${filepath##*/}"
      CHECKSUM_FAIL=1
    fi
  done < "$CHECKSUMS_FILE"
  if [ "$CHECKSUM_FAIL" -eq 0 ]; then
    log "Config integrity OK"
  else
    # Re-baseline after alerting so we don't fire on the same change forever
    log "Re-baselining checksums after config change alert"
    > "$CHECKSUMS_FILE"
    for f in "${CONFIG_FILES[@]}"; do
      if [ -f "$f" ]; then
        shasum -a 256 "$f" >> "$CHECKSUMS_FILE"
      fi
    done
  fi
else
  # First run: create baseline checksums
  log "Creating baseline checksums"
  > "$CHECKSUMS_FILE"
  for f in "${CONFIG_FILES[@]}"; do
    if [ -f "$f" ]; then
      shasum -a 256 "$f" >> "$CHECKSUMS_FILE"
    fi
  done
  log "Baseline checksums created at ${CHECKSUMS_FILE}"
fi

# --- Check 3: Cost Sanity ---
# Check if codexbar or any cost tracking file exists
COST_FILE="${OPENCLAW_DIR}/cost-tracking/daily-spend.json"
CODEXBAR_COST="${HOME}/.codexbar/costs.json"

if [ -f "$COST_FILE" ]; then
  # If a structured cost file exists, check it
  DAILY_SPEND=$(cat "$COST_FILE" 2>/dev/null | grep -o '"today":[0-9.]*' | head -1 | cut -d: -f2 || echo "0")
  if [ -n "$DAILY_SPEND" ] && [ "$(echo "$DAILY_SPEND > 50" | bc -l 2>/dev/null || echo 0)" -eq 1 ]; then
    add_alert "CRITICAL" "Daily API spend exceeds \$50 threshold: \$${DAILY_SPEND}"
  else
    log "Cost check OK (daily: \$${DAILY_SPEND:-unknown})"
  fi
elif [ -f "$CODEXBAR_COST" ]; then
  log "Cost file found at codexbar, deferring to cost-watchdog.sh"
else
  log "No cost tracking files found (not an error — cost-watchdog.sh handles this)"
fi

# --- Check 4: Heartbeat Freshness ---
if [ -f "$HEARTBEAT_FILE" ]; then
  HEARTBEAT_MTIME=$(stat -f %m "$HEARTBEAT_FILE" 2>/dev/null || echo "0")
  HEARTBEAT_AGE=$(( NOW - HEARTBEAT_MTIME ))
  if [ "$HEARTBEAT_AGE" -gt "$HEARTBEAT_MAX_AGE_SECONDS" ]; then
    HOURS_AGO=$(( HEARTBEAT_AGE / 3600 ))
    add_alert "WARNING" "Heartbeat state stale: last updated ${HOURS_AGO}h ago"
  else
    MINS_AGO=$(( HEARTBEAT_AGE / 60 ))
    log "Heartbeat OK (updated ${MINS_AGO}m ago)"
  fi
else
  add_alert "INFO" "No heartbeat-state.json found at expected path"
fi

# --- Write Alerts ---
if [ ${#ALERTS[@]} -gt 0 ]; then
  # Read existing alerts if file exists
  EXISTING="[]"
  if [ -f "$ALERTS_FILE" ]; then
    EXISTING=$(cat "$ALERTS_FILE" 2>/dev/null || echo "[]")
    # Validate it's JSON array-ish
    if ! echo "$EXISTING" | grep -q '^\['; then
      EXISTING="[]"
    fi
  fi

  # Build new alerts JSON
  NEW_ALERTS="["
  for i in "${!ALERTS[@]}"; do
    if [ "$i" -gt 0 ]; then
      NEW_ALERTS+=","
    fi
    NEW_ALERTS+="${ALERTS[$i]}"
  done
  NEW_ALERTS+="]"

  # Merge: append new alerts to existing (simple approach — keep last 50)
  # Use python if available for proper JSON merge, fallback to raw write
  if command -v python3 &>/dev/null; then
    python3 -c "
import json, sys
try:
    existing = json.loads('''${EXISTING}''')
except:
    existing = []
try:
    new = json.loads('''${NEW_ALERTS}''')
except:
    new = []
merged = (existing + new)[-50:]  # Keep last 50 alerts
print(json.dumps(merged, indent=2))
" > "$ALERTS_FILE"
  else
    echo "$NEW_ALERTS" > "$ALERTS_FILE"
  fi

  log "Wrote ${#ALERTS[@]} alert(s) to ${ALERTS_FILE}"

  # macOS notification for CRITICAL alerts
  for alert in "${ALERTS[@]}"; do
    if echo "$alert" | grep -q '"CRITICAL"'; then
      MSG=$(echo "$alert" | grep -o '"message":"[^"]*"' | cut -d'"' -f4)
      osascript -e "display notification \"${MSG}\" with title \"⚠️ OpenClaw Watchdog\"" 2>/dev/null || true
    fi
  done
else
  log "All checks passed — no alerts"
fi

exit 0
