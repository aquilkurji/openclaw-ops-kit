#!/usr/bin/env bash
# context-sentinel.sh — Monitor session context usage, write warning/critical flags
# Flags are checked by the heartbeat. Thresholds: >50% warning, >60% critical.
#
# This wraps and replaces the older context_watchdog.sh with:
#   - Proper JSON state output (not just flag files)
#   - Configurable thresholds
#   - Integration with heartbeat-state.json
#   - History tracking for trend analysis
#
# Usage:
#   context-sentinel.sh              # Run check, write flags
#   context-sentinel.sh --status     # Show current state without modifying
#   context-sentinel.sh --clear      # Clear all flags
#
# Exit codes:
#   0 = OK (context below warning threshold)
#   1 = WARNING (>50%)
#   2 = CRITICAL (>60%)
#   3 = error (can't get status)

set -uo pipefail

WS="${OPENCLAW_WORKSPACE:-$(cd "$(dirname "$0")/.." && pwd)}"
STATE_DIR="$WS/state"
WARNING_FILE="$WS/scripts/.context_warning"
CRITICAL_FILE="$WS/scripts/.context_critical"
SENTINEL_STATE="$STATE_DIR/context-sentinel.json"

WARN_THRESHOLD="${WARN_THRESHOLD:-50}"
CRIT_THRESHOLD="${CRIT_THRESHOLD:-60}"

mkdir -p "$STATE_DIR"

# Initialize state if missing
if [[ ! -f "$SENTINEL_STATE" ]]; then
    echo '{"last_check":null,"status":"unknown","percentage":0,"session":"","history":[]}' > "$SENTINEL_STATE"
fi

get_context_pct() {
    # Try `openclaw status` first — parse percentage from session table
    local status_output
    status_output=$(openclaw status 2>/dev/null || echo "")

    if [[ -z "$status_output" ]]; then
        echo "-1"
        return
    fi

    local worst_pct=0
    local worst_session=""

    while IFS= read -r line; do
        if [[ "$line" =~ \(([0-9]+)%\) ]]; then
            local pct="${BASH_REMATCH[1]}"
            local session
            session=$(echo "$line" | awk -F'│' '{gsub(/^ +| +$/, "", $2); print $2}' 2>/dev/null || echo "unknown")
            if [[ "$pct" -gt "$worst_pct" ]]; then
                worst_pct=$pct
                worst_session=$session
            fi
        fi
    done <<< "$status_output"

    echo "${worst_pct}:${worst_session}"
}

cmd_check() {
    local now
    now=$(date -u '+%Y-%m-%dT%H:%M:%SZ')
    local now_local
    now_local=$(date '+%Y-%m-%d %H:%M %Z')

    local result
    result=$(get_context_pct)

    if [[ "$result" == "-1" ]]; then
        echo "❌ Could not get OpenClaw status"
        # Update state
        local tmp; tmp=$(mktemp)
        jq --arg ts "$now" '.last_check = $ts | .status = "error"' "$SENTINEL_STATE" > "$tmp" && mv "$tmp" "$SENTINEL_STATE"
        exit 3
    fi

    local pct="${result%%:*}"
    local session="${result#*:}"

    echo "Context Sentinel @ $now_local"
    echo "Worst session: $session at ${pct}%"

    # Update state JSON
    local status_label="ok"
    local exit_code=0

    if [[ "$pct" -ge "$CRIT_THRESHOLD" ]]; then
        status_label="critical"
        exit_code=2
        echo "🔴 CRITICAL: ${pct}% context used (threshold: ${CRIT_THRESHOLD}%)"
        echo "${now_local} CRITICAL: ${pct}% — $session" > "$CRITICAL_FILE"
        echo "${now_local} WARNING: ${pct}% — $session" > "$WARNING_FILE"
    elif [[ "$pct" -ge "$WARN_THRESHOLD" ]]; then
        status_label="warning"
        exit_code=1
        echo "⚠️  WARNING: ${pct}% context used (threshold: ${WARN_THRESHOLD}%)"
        echo "${now_local} WARNING: ${pct}% — $session" > "$WARNING_FILE"
        rm -f "$CRITICAL_FILE" 2>/dev/null
    else
        status_label="ok"
        exit_code=0
        echo "✅ OK: ${pct}% context used"
        rm -f "$WARNING_FILE" "$CRITICAL_FILE" 2>/dev/null
    fi

    # Write state JSON with history
    local tmp; tmp=$(mktemp)
    jq --arg ts "$now" \
       --arg status "$status_label" \
       --argjson pct "$pct" \
       --arg session "$session" \
       '
       .last_check = $ts |
       .status = $status |
       .percentage = $pct |
       .session = $session |
       .history += [{"ts": $ts, "pct": $pct, "status": $status}] |
       .history |= .[-100:]
       ' "$SENTINEL_STATE" > "$tmp" && mv "$tmp" "$SENTINEL_STATE"

    exit $exit_code
}

cmd_status() {
    if [[ ! -f "$SENTINEL_STATE" ]]; then
        echo "No sentinel state found"
        exit 0
    fi
    jq -r '
        "Last check: \(.last_check // "never")",
        "Status: \(.status)",
        "Context: \(.percentage)%",
        "Session: \(.session)",
        "History (last 5):",
        (.history | .[-5:][] | "  \(.ts) — \(.pct)% (\(.status))")
    ' "$SENTINEL_STATE"
}

cmd_clear() {
    rm -f "$WARNING_FILE" "$CRITICAL_FILE" 2>/dev/null
    local tmp; tmp=$(mktemp)
    jq '.status = "cleared" | .percentage = 0' "$SENTINEL_STATE" > "$tmp" && mv "$tmp" "$SENTINEL_STATE"
    echo "✅ Flags cleared"
}

case "${1:-check}" in
    --status|-s) cmd_status ;;
    --clear|-c)  cmd_clear ;;
    check|*)     cmd_check ;;
esac
