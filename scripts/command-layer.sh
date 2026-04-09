#!/usr/bin/env bash
# command-layer.sh — Deterministic health monitor for OpenClaw
# Replaces the monitor agent's heartbeat entirely.
# Runs via cron every 15 minutes.
#
# Exit codes: 0=healthy, 1=warnings, 2=critical
# Alerts go ONLY to #bot-logs (1476653718953791488). NEVER to #home.
#
# HARDCODED SAFETY: The string "1476653683960975361" (#home channel ID)
# must NEVER appear as a message target in this script.

set -euo pipefail

# ── Constants ────────────────────────────────────────────────────────
readonly ALERT_CHANNEL="1476653718953791488"  # #bot-logs ONLY
readonly FORBIDDEN_CHANNEL="1476653683960975361"  # #home — NEVER send here
readonly GATEWAY_URL="http://127.0.0.1:18789"
readonly STATE_DIR="$HOME/.openclaw/scripts"
readonly STATE_FILE="${STATE_DIR}/.command-layer-state.json"
readonly LOG_FILE="$HOME/.openclaw/workspace openrouter/logs/command-layer.log"
readonly SENTINEL_ALERTS="$HOME/.openclaw/sentinel/.pending_alerts.json"
readonly DEDUP_WINDOW_SECONDS=3600  # 1 hour
readonly MAX_CONSECUTIVE_CRON_ERRORS=3

# ── Logging ──────────────────────────────────────────────────────────
log() {
    local level="$1"; shift
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "[${ts}] [${level}] $*" >> "${LOG_FILE}"
}

# ── State Management ────────────────────────────────────────────────
init_state() {
    if [[ ! -f "$STATE_FILE" ]]; then
        echo '{}' > "$STATE_FILE"
    fi
}

# Check if an alert key was sent within the dedup window
is_deduped() {
    local key="$1"
    local now
    now="$(date +%s)"
    
    if [[ ! -f "$STATE_FILE" ]]; then
        return 1  # Not deduped
    fi
    
    local last_sent
    last_sent="$(python3 -c "
import json, sys
try:
    d = json.load(open('${STATE_FILE}'))
    print(d.get('${key}', 0))
except:
    print(0)
" 2>/dev/null || echo 0)"
    
    local elapsed=$(( now - last_sent ))
    if (( elapsed < DEDUP_WINDOW_SECONDS )); then
        return 0  # Is deduped (was sent recently)
    fi
    return 1  # Not deduped (ok to send)
}

# Mark an alert key as sent now
mark_sent() {
    local key="$1"
    local now
    now="$(date +%s)"
    
    python3 -c "
import json
try:
    d = json.load(open('${STATE_FILE}'))
except:
    d = {}
d['${key}'] = ${now}
json.dump(d, open('${STATE_FILE}', 'w'), indent=2)
" 2>/dev/null || true
}

# ── Alert Sending ────────────────────────────────────────────────────
# SAFETY: This function REFUSES to send to #home
send_alert() {
    local message="$1"
    local alert_key="$2"
    
    # TRIPLE CHECK: Never send to forbidden channel
    if [[ "$ALERT_CHANNEL" == "$FORBIDDEN_CHANNEL" ]]; then
        log "FATAL" "ALERT_CHANNEL equals FORBIDDEN_CHANNEL — refusing to send"
        return 1
    fi
    
    # Dedup check
    if is_deduped "$alert_key"; then
        log "INFO" "Alert '${alert_key}' suppressed (dedup window)"
        return 0
    fi
    
    log "ALERT" "Sending: ${message}"
    
    # Send via OpenClaw CLI
    local result
    result="$(openclaw message send \
        --channel discord \
        --target "$ALERT_CHANNEL" \
        --message "$message" \
        --json 2>&1)" || {
        log "ERROR" "Failed to send alert: ${result}"
        return 1
    }
    
    mark_sent "$alert_key"
    log "INFO" "Alert sent and dedup key '${alert_key}' marked"
}

# ── Health Checks ────────────────────────────────────────────────────
exit_code=0
alerts=()
warnings=()

# Check 1: Gateway alive
check_gateway() {
    local http_code
    http_code="$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 5 --max-time 10 "$GATEWAY_URL" 2>/dev/null || echo "000")"
    
    if [[ "$http_code" == "000" ]]; then
        alerts+=("🚨 GATEWAY DOWN — no response from ${GATEWAY_URL}")
        exit_code=2
        log "CRITICAL" "Gateway unreachable"
    elif [[ "$http_code" -ge 500 ]]; then
        alerts+=("🚨 GATEWAY ERROR — HTTP ${http_code}")
        exit_code=2
        log "CRITICAL" "Gateway returned HTTP ${http_code}"
    elif [[ "$http_code" -ge 400 ]]; then
        warnings+=("⚠️ Gateway returned HTTP ${http_code}")
        [[ $exit_code -lt 1 ]] && exit_code=1
        log "WARN" "Gateway returned HTTP ${http_code}"
    else
        log "INFO" "Gateway OK (HTTP ${http_code})"
    fi
}

# Check 2: Cron job health
check_crons() {
    local cron_json
    cron_json="$(openclaw cron list --json 2>/dev/null)" || {
        warnings+=("⚠️ Could not fetch cron job list")
        [[ $exit_code -lt 1 ]] && exit_code=1
        log "WARN" "Failed to fetch cron list"
        return
    }
    
    local failing_jobs
    failing_jobs="$(echo "$cron_json" | python3 -c "
import json, sys
try:
    d = json.load(sys.stdin)
    jobs = d.get('jobs', [])
    failing = []
    for j in jobs:
        if not j.get('enabled', False):
            continue
        errs = j.get('state', {}).get('consecutiveErrors', 0)
        if errs > ${MAX_CONSECUTIVE_CRON_ERRORS}:
            failing.append(f\"{j['name']} ({j['agentId']}): {errs} consecutive errors\")
    if failing:
        print('\n'.join(failing))
except Exception as e:
    print(f'PARSE_ERROR: {e}', file=sys.stderr)
" 2>/dev/null)" || true
    
    if [[ -n "$failing_jobs" ]]; then
        warnings+=("⚠️ Cron jobs with >${MAX_CONSECUTIVE_CRON_ERRORS} errors:\n${failing_jobs}")
        [[ $exit_code -lt 1 ]] && exit_code=1
        log "WARN" "Failing cron jobs: ${failing_jobs}"
    else
        log "INFO" "All cron jobs healthy"
    fi
}

# Check 3: Sentinel alerts
check_sentinel() {
    if [[ ! -f "$SENTINEL_ALERTS" ]]; then
        log "INFO" "No sentinel alerts file"
        return
    fi
    
    local alert_count
    alert_count="$(python3 -c "
import json
try:
    d = json.load(open('${SENTINEL_ALERTS}'))
    if isinstance(d, list):
        print(len(d))
    else:
        print(0)
except:
    print(0)
" 2>/dev/null || echo 0)"
    
    if [[ "$alert_count" -gt 0 ]]; then
        alerts+=("🚨 ${alert_count} pending Sentinel alert(s) — check ${SENTINEL_ALERTS}")
        exit_code=2
        log "CRITICAL" "${alert_count} pending sentinel alerts"
    else
        log "INFO" "No pending sentinel alerts"
    fi
}

# Check 4: Dashboard/workspace data freshness
check_freshness() {
    local bridge_file="$HOME/.openclaw/workspace openrouter/memory/session-bridge.md"
    if [[ -f "$bridge_file" ]]; then
        local age_seconds
        age_seconds="$(python3 -c "
import os, time
mtime = os.path.getmtime('${bridge_file}')
print(int(time.time() - mtime))
" 2>/dev/null || echo 0)"
        
        # Warn if session-bridge hasn't been updated in 6 hours
        if (( age_seconds > 21600 )); then
            local hours=$(( age_seconds / 3600 ))
            warnings+=("⚠️ session-bridge.md is ${hours}h stale")
            [[ $exit_code -lt 1 ]] && exit_code=1
            log "WARN" "session-bridge.md is ${hours}h old"
        else
            log "INFO" "session-bridge.md is fresh (${age_seconds}s old)"
        fi
    else
        log "WARN" "session-bridge.md not found"
    fi
}

# Check 5: Disk space
check_disk() {
    local usage_pct
    usage_pct="$(df -h / | awk 'NR==2 {gsub(/%/,"",$5); print $5}')"
    
    if (( usage_pct > 90 )); then
        alerts+=("🚨 Disk usage at ${usage_pct}%")
        exit_code=2
        log "CRITICAL" "Disk usage ${usage_pct}%"
    elif (( usage_pct > 80 )); then
        warnings+=("⚠️ Disk usage at ${usage_pct}%")
        [[ $exit_code -lt 1 ]] && exit_code=1
        log "WARN" "Disk usage ${usage_pct}%"
    else
        log "INFO" "Disk OK (${usage_pct}%)"
    fi
}

# ── Main ─────────────────────────────────────────────────────────────
main() {
    log "INFO" "=== Command Layer health check started ==="
    
    init_state
    
    # Run all checks
    check_gateway
    check_crons
    check_sentinel
    check_freshness
    check_disk
    
    # Send critical alerts
    for alert in "${alerts[@]+"${alerts[@]}"}"; do
        send_alert "$alert" "$(echo "$alert" | shasum -a 256 2>/dev/null | cut -d' ' -f1)"
    done
    
    # Send warnings (bundled)
    if [[ ${#warnings[@]} -gt 0 ]]; then
        local warn_msg="⚠️ **Command Layer Warnings** ($(date '+%H:%M %Z')):"
        for w in "${warnings[@]}"; do
            warn_msg+="\n• ${w}"
        done
        send_alert "$warn_msg" "warnings_bundle"
    fi
    
    # Summary log
    log "INFO" "Check complete: exit=${exit_code}, alerts=${#alerts[@]}, warnings=${#warnings[@]}"
    
    # ── Log Rotation (every run, lightweight) ────────────────────────
    local max_bytes=5242880  # 5MB
    local rotate_logs=(
        "${LOG_FILE}"
        "$HOME/.openclaw/logs/gateway.log"
        "$HOME/.openclaw/logs/gateway.err.log"
        "$HOME/.openclaw/logs/watchdog.log"
        "$HOME/.openclaw/logs/heartbeat-watchdog.log"
        "$HOME/.openclaw/logs/node.log"
    )
    for logpath in "${rotate_logs[@]}"; do
        if [[ -f "$logpath" ]]; then
            local size
            size=$(stat -f%z "$logpath" 2>/dev/null || echo 0)
            if (( size > max_bytes )); then
                tail -2000 "$logpath" > "${logpath}.tmp" && mv "${logpath}.tmp" "$logpath"
                log "INFO" "Rotated ${logpath} (was ${size} bytes)"
            fi
        fi
    done

    # ── /tmp/openclaw log cleanup (gateway daily logs + dashboard-refresh) ──
    # Gateway creates date-stamped logs that grow 30-70MB/day and never cleans up.
    # Delete logs older than 3 days. Truncate dashboard-refresh if over 1MB.
    if [[ -d "/tmp/openclaw" ]]; then
        # Remove gateway daily logs older than 3 days
        find /tmp/openclaw -name "openclaw-*.log" -mtime +3 -delete 2>/dev/null
        local cleaned=$?
        if [[ $cleaned -eq 0 ]]; then
            local old_count
            old_count=$(find /tmp/openclaw -name "openclaw-*.log" -mtime +3 2>/dev/null | wc -l | tr -d ' ')
            [[ "$old_count" -gt 0 ]] && log "INFO" "Cleaned $old_count old gateway log(s) from /tmp/openclaw"
        fi
        # Rotate dashboard-refresh.log if over 1MB
        local dr_log="/tmp/openclaw/dashboard-refresh.log"
        if [[ -f "$dr_log" ]]; then
            local dr_size
            dr_size=$(stat -f%z "$dr_log" 2>/dev/null || echo 0)
            if (( dr_size > 1048576 )); then
                tail -500 "$dr_log" > "${dr_log}.tmp" && mv "${dr_log}.tmp" "$dr_log"
                log "INFO" "Rotated dashboard-refresh.log (was ${dr_size} bytes)"
            fi
        fi
    fi

    log "INFO" "=== Command Layer health check finished ==="
    
    exit $exit_code
}

main "$@"
