#!/bin/bash
# Heartbeat Watchdog — ensures heartbeats are actually firing
# Runs every 10 minutes via LaunchAgent
# If no heartbeat in last 90 minutes, restart gateway
#
# Uses heartbeat-state.json (updated by heartbeats themselves) instead of
# parsing gateway.log, which may not contain [heartbeat] entries after restarts.

# LaunchAgents run with minimal PATH — ensure Homebrew binaries (node, openclaw) are found
export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:$PATH"

STATE_FILE="$HOME/.openclaw/workspace openrouter/memory/heartbeat-state.json"
ALERT_FILE="$HOME/.openclaw/workspace openrouter/.pending_alerts.json"
MAX_AGE_SECONDS=5400  # 90 minutes
GRACE_PERIOD=1200     # 20 minutes — skip check if gateway started recently

# Grace period: if gateway PID is younger than GRACE_PERIOD, skip the check.
# This prevents the death loop where a freshly restarted gateway gets killed
# before it can fire its first heartbeat.
GW_PID=$(pgrep -f "openclaw.*gateway" 2>/dev/null | head -1)
if [ -n "$GW_PID" ]; then
    # Get process start time (epoch) via ps
    PID_START=$(ps -o lstart= -p "$GW_PID" 2>/dev/null)
    if [ -n "$PID_START" ]; then
        PID_EPOCH=$(date -j -f "%a %b %d %H:%M:%S %Y" "$PID_START" "+%s" 2>/dev/null)
        if [ -n "$PID_EPOCH" ]; then
            PID_AGE=$(( $(date "+%s") - PID_EPOCH ))
            if [ "$PID_AGE" -lt "$GRACE_PERIOD" ]; then
                echo "$(date -Iseconds) [watchdog] GRACE: Gateway PID $GW_PID is only ${PID_AGE}s old (<${GRACE_PERIOD}s). Skipping check."
                exit 0
            fi
        fi
    fi
fi

# Try heartbeat-state.json first (most reliable)
# Use Python for timezone-aware parsing (handles +03:00, Z, +00:00, etc.)
if [ -f "$STATE_FILE" ]; then
    LAST_EPOCH=$(python3 -c "
import json, sys
from datetime import datetime, timezone
try:
    with open('$STATE_FILE') as f:
        d = json.load(f)
    ts = d.get('lastHeartbeatCompleted') or d.get('lastHeartbeat', '')
    if not ts:
        sys.exit(1)
    dt = datetime.fromisoformat(ts)
    # Ensure timezone-aware (assume UTC if naive)
    if dt.tzinfo is None:
        dt = dt.replace(tzinfo=timezone.utc)
    print(int(dt.timestamp()))
except Exception:
    sys.exit(1)
" 2>/dev/null)
fi

# Fallback to gateway log if state file unavailable
if [ -z "$LAST_EPOCH" ]; then
    LOG="$HOME/.openclaw/logs/gateway.log"
    LAST_HB=$(grep '\[heartbeat\] started' "$LOG" 2>/dev/null | tail -1 | grep -oE '20[0-9]{2}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}')
    if [ -z "$LAST_HB" ]; then
        echo "$(date -Iseconds) [watchdog] No heartbeat data found in state file or log"
        exit 0
    fi
    # Log timestamps are UTC — convert explicitly
    LAST_EPOCH=$(TZ=UTC date -j -f "%Y-%m-%dT%H:%M:%S" "$LAST_HB" "+%s" 2>/dev/null)
fi

NOW_EPOCH=$(date "+%s")

if [ -z "$LAST_EPOCH" ]; then
    echo "$(date -Iseconds) [watchdog] Could not parse heartbeat timestamp: $LAST_HB"
    exit 0
fi

AGE=$((NOW_EPOCH - LAST_EPOCH))

if [ "$AGE" -gt "$MAX_AGE_SECONDS" ]; then
    echo "$(date -Iseconds) [watchdog] ALERT: Last heartbeat was ${AGE}s ago ($((AGE/60))m, >${MAX_AGE_SECONDS}s). Restarting gateway."
    
    # Restart gateway
    /opt/homebrew/bin/openclaw gateway restart 2>&1
    
    # Write alert
    echo "[{\"severity\":\"WARNING\",\"source\":\"heartbeat-watchdog\",\"message\":\"Heartbeats were dead for $((AGE/60))m. Gateway restarted automatically.\",\"timestamp\":\"$(date -Iseconds)\"}]" > "$ALERT_FILE"
    
    echo "$(date -Iseconds) [watchdog] Gateway restarted. Alert written."
else
    echo "$(date -Iseconds) [watchdog] OK: Last heartbeat ${AGE}s ago ($((AGE/60))m, within ${MAX_AGE_SECONDS}s threshold)"
fi
