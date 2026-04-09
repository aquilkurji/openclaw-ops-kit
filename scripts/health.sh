#!/usr/bin/env bash
# health.sh — System health dashboard
# Usage: scripts/health.sh
# Shows: gateway, agents, cron, sentinel, disk, flags — all in one shot

set -uo pipefail

WS="${OPENCLAW_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}"
GANN_DIR="$HOME/projects/wd-gann-decode"
NOW=$(date "+%Y-%m-%d %H:%M %Z")

echo "═══ SYSTEM HEALTH [$NOW] ═══"
echo ""

# ─── Gateway ───
echo "▸ GATEWAY:"
GW_PID=$(pgrep -f "openclaw-gateway" 2>/dev/null || echo "")
if [[ -n "$GW_PID" ]]; then
  # Get uptime via ps
  GW_UP=$(ps -o etime= -p "$GW_PID" 2>/dev/null | tr -d ' ')
  echo "  ✅ Running (pid $GW_PID, uptime $GW_UP)"
else
  # Try launchctl
  GW_LC=$(launchctl list 2>/dev/null | grep "ai.openclaw.gateway" || echo "")
  if [[ -n "$GW_LC" ]]; then
    GW_PID2=$(echo "$GW_LC" | awk '{print $1}')
    if [[ "$GW_PID2" != "-" && -n "$GW_PID2" ]]; then
      GW_UP=$(ps -o etime= -p "$GW_PID2" 2>/dev/null | tr -d ' ')
      echo "  ✅ Running via LaunchAgent (pid $GW_PID2, uptime $GW_UP)"
    else
      echo "  ❌ LaunchAgent loaded but not running"
    fi
  else
    echo "  ❌ Not running"
  fi
fi
echo ""

# ─── Agents ───
echo "▸ AGENTS:"
openclaw status --all 2>/dev/null | grep -A 20 "^Agents$" | grep "│" | grep -vE "^[├└┌│].*Agent.*Bootstrap|sessions\.json" | while IFS= read -r line; do
  # Extract agent name and active time
  NAME=$(echo "$line" | awk -F'│' '{gsub(/^ +| +$/, "", $2); print $2}')
  ACTIVE=$(echo "$line" | awk -F'│' '{gsub(/^ +| +$/, "", $5); print $5}')
  SESSIONS=$(echo "$line" | awk -F'│' '{gsub(/^ +| +$/, "", $4); print $4}')
  [[ -n "$NAME" && "$NAME" != " " ]] && printf "  %-30s %3s sessions  active %s\n" "$NAME" "$SESSIONS" "$ACTIVE"
done
echo ""

# ─── Sessions (active, with context %) ───
echo "▸ ACTIVE SESSIONS:"
openclaw status 2>/dev/null | awk '/Sessions/,/^$/' | grep "│" | grep -v "^├\|^└\|^┌" | while IFS= read -r line; do
  # Only show lines with actual data (skip headers/borders)
  if echo "$line" | grep -qE "\([0-9]+%\)"; then
    # Extract key parts: session key, age, tokens
    KEY=$(echo "$line" | awk -F'│' '{print $2}' | tr -d ' ' | head -c 35)
    AGE=$(echo "$line" | awk -F'│' '{print $4}' | tr -d ' ')
    TOKENS=$(echo "$line" | awk -F'│' '{print $6}' | tr -d ' ')
    printf "  %-35s %8s  %s\n" "$KEY" "$AGE" "$TOKENS"
  fi
done
echo ""

# ─── Cron Jobs ───
echo "▸ CRON JOBS:"
if command -v openclaw &>/dev/null; then
  openclaw cron list 2>/dev/null | while IFS= read -r line; do
    # Skip the header line
    if echo "$line" | grep -qvE "^ID|^$"; then
      NAME=$(echo "$line" | awk '{print $2}')
      NEXT=$(echo "$line" | awk '{for(i=1;i<=NF;i++) if($i ~ /^in/) {for(j=i;j<=i+1&&j<=NF;j++) printf $j" "; break}}')
      STATUS=$(echo "$line" | awk '{for(i=1;i<=NF;i++) if($i=="idle"||$i=="running"||$i=="disabled") print $i}')
      [[ -n "$NAME" && "$NAME" != "Name" ]] && printf "  %-22s %-8s %s\n" "$NAME" "$STATUS" "$NEXT"
    fi
  done
fi
echo ""

# ─── Sentinel ───
echo "▸ SENTINEL:"
SENTINEL_PID=$(launchctl list 2>/dev/null | grep "ai.openclaw.sentinel" | awk '{print $1}')
if [[ -n "$SENTINEL_PID" && "$SENTINEL_PID" != "-" ]]; then
  echo "  ✅ Running (pid $SENTINEL_PID)"
else
  SEN_STATUS=$(launchctl list 2>/dev/null | grep "ai.openclaw.sentinel" | awk '{print $2}')
  if [[ "$SEN_STATUS" == "0" || "$SEN_STATUS" == "1" ]]; then
    echo "  ⏸️  Loaded but idle (exit $SEN_STATUS)"
  else
    echo "  ❌ Not loaded"
  fi
fi
ALERTS="$WS/.pending_alerts.json"
if [[ -f "$ALERTS" ]]; then
  ALERT_COUNT=$(python3 -c "import json; print(len(json.load(open('$ALERTS'))))" 2>/dev/null || echo "?")
  echo "  📋 Pending alerts: $ALERT_COUNT"
else
  echo "  📋 Pending alerts: 0"
fi
echo ""

# ─── Heartbeat State ───
echo "▸ HEARTBEAT STATE:"
HB_STATE="$WS/memory/heartbeat-state.json"
if [[ -f "$HB_STATE" ]]; then
  python3 -c "
import json, sys
try:
    d = json.load(open('$HB_STATE'))
    for k, v in d.items():
        print(f'  {k}: {v}')
except:
    print('  (parse error)')
" 2>/dev/null
else
  echo "  (no state file yet)"
fi
echo ""

# ─── Disk Usage ───
echo "▸ DISK:"
WS_SIZE=$(du -sh "$WS" 2>/dev/null | awk '{print $1}')
echo "  Workspace: $WS_SIZE"
if [[ -d "$GANN_DIR" ]]; then
  GANN_SIZE=$(du -sh "$GANN_DIR" 2>/dev/null | awk '{print $1}')
  echo "  Gann project: $GANN_SIZE"
fi
LOGS_SIZE=$(du -sh $HOME/.openclaw/logs 2>/dev/null | awk '{print $1}' || echo "?")
echo "  OpenClaw logs: $LOGS_SIZE"
echo ""

# ─── Flag Files ───
echo "▸ FLAGS:"
FOUND=0
for FLAG in "$WS/scripts/.context_warning" "$WS/scripts/.context_critical" "$WS/.pending_alerts.json"; do
  if [[ -f "$FLAG" ]]; then
    FNAME=$(basename "$FLAG")
    echo "  ⚡ $FNAME: $(head -1 "$FLAG" | head -c 80)"
    FOUND=1
  fi
done
[[ "$FOUND" -eq 0 ]] && echo "  ✅ No active flags"

echo ""
echo "═══ END HEALTH ═══"
