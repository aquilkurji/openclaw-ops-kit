#!/bin/bash
# Sherlock Gateway Watchdog
# Runs independently of OpenClaw via launchd
# Checks gateway health, restarts if needed, sends Discord alerts

export PATH="/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin"

GATEWAY_URL="http://127.0.0.1:18789"
WEBHOOK_URL="https://discord.com/api/webhooks/1476950169839730758/jT46S5aHqV28RU9vsYZCB2d6gAFJt6T3aw41N7aYJeBIl_ql6HnvShSgzvHXVyAFEP41"
LAUNCHD_LABEL="ai.openclaw.gateway"
STATE_FILE="$HOME/.openclaw/watchdog-state"
LOG_FILE="$HOME/.openclaw/logs/watchdog.log"
FAIL_COUNT_FILE="$HOME/.openclaw/watchdog-fails"
MAX_FAILS_BEFORE_ALERT=2
MAX_FAILS_BEFORE_HARD_RESTART=5

# Ensure log dir exists
mkdir -p $HOME/.openclaw/logs

log() {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOG_FILE"
}

send_discord() {
    local message="$1"
    local color="$2"  # decimal color
    curl -s -X POST "$WEBHOOK_URL" \
        -H "Content-Type: application/json" \
        -d "{\"embeds\":[{\"title\":\"🔍 Sherlock Watchdog\",\"description\":\"$message\",\"color\":$color,\"timestamp\":\"$(date -u '+%Y-%m-%dT%H:%M:%SZ')\"}]}" \
        >> "$LOG_FILE" 2>&1
}

# Check WiFi connectivity first
check_network() {
    # Try ping first, fall back to curl if ping unavailable
    if ! /sbin/ping -c 1 -W 2 8.8.8.8 > /dev/null 2>&1 && \
       ! curl -s -o /dev/null --max-time 3 https://dns.google > /dev/null 2>&1; then
        log "WARN: Network unreachable, attempting WiFi reconnect"
        # Get current WiFi interface
        local wifi_if=$(networksetup -listallhardwareports | awk '/Wi-Fi/{getline; print $2}')
        if [ -n "$wifi_if" ]; then
            # Get current SSID (airport removed in macOS 15+, use networksetup)
            local ssid=$(networksetup -getairportnetwork "$wifi_if" 2>/dev/null | awk -F': ' '{print $2}')
            if [ -z "$ssid" ] || echo "$ssid" | grep -qi "not associated"; then
                log "WARN: Not connected to WiFi, toggling interface"
                networksetup -setairportpower "$wifi_if" off 2>/dev/null
                sleep 2
                networksetup -setairportpower "$wifi_if" on 2>/dev/null
                sleep 5
            fi
        fi
        # Try DNS flush
        dscacheutil -flushcache 2>/dev/null
        killall -HUP mDNSResponder 2>/dev/null
        
        # Recheck
        if ! /sbin/ping -c 1 -W 3 8.8.8.8 > /dev/null 2>&1 && \
           ! curl -s -o /dev/null --max-time 3 https://dns.google > /dev/null 2>&1; then
            log "ERROR: Network still unreachable after recovery attempt"
            return 1
        else
            log "OK: Network recovered after WiFi fix"
        fi
    fi
    return 0
}

# Check gateway health
check_gateway() {
    local response
    response=$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 "$GATEWAY_URL" 2>/dev/null)
    if [ "$response" = "000" ]; then
        return 1  # No response at all
    fi
    return 0  # Any HTTP response means it's alive
}

# Get current fail count
get_fails() {
    if [ -f "$FAIL_COUNT_FILE" ]; then
        cat "$FAIL_COUNT_FILE"
    else
        echo "0"
    fi
}

set_fails() {
    echo "$1" > "$FAIL_COUNT_FILE"
}

# Get previous state
get_state() {
    if [ -f "$STATE_FILE" ]; then
        cat "$STATE_FILE"
    else
        echo "unknown"
    fi
}

set_state() {
    echo "$1" > "$STATE_FILE"
}

# --- Main Logic ---

# Check network first
if ! check_network; then
    log "Skipping gateway check — network is down"
    exit 0
fi

# Check gateway
if check_gateway; then
    # Gateway is healthy
    fails=$(get_fails)
    prev_state=$(get_state)
    
    log "OK: Gateway healthy"
    if [ "$prev_state" = "down" ]; then
        # Was down, now back — send recovery alert
        log "RECOVERY: Gateway back online after $fails failed checks"
        send_discord "✅ **Back online** — recovered after $fails failed health checks" 3066993
        set_fails 0
        set_state "up"
    elif [ "$fails" != "0" ]; then
        # Had some fails but recovered before alert threshold
        log "OK: Gateway recovered (had $fails transient failures)"
        set_fails 0
    fi
    
    set_state "up"
else
    # Gateway is down
    fails=$(get_fails)
    fails=$((fails + 1))
    set_fails "$fails"
    log "FAIL #$fails: Gateway not responding"
    
    if [ "$fails" -eq "$MAX_FAILS_BEFORE_ALERT" ]; then
        # First alert
        set_state "down"
        send_discord "⚠️ **Gateway is down** — not responding after $fails checks. KeepAlive should auto-restart. Monitoring..." 15158332
        log "ALERT: Sent first down notification"
    fi
    
    if [ "$fails" -ge "$MAX_FAILS_BEFORE_HARD_RESTART" ]; then
        # Hard restart — kill everything and let launchd restart
        log "HARD RESTART: $fails consecutive failures, forcing restart"
        send_discord "🔴 **Forcing hard restart** — gateway unresponsive after $fails checks. Killing process and restarting..." 15548997
        
        # Kill any stuck gateway processes
        pkill -f "openclaw-gateway" 2>/dev/null
        pkill -f "openclaw.*gateway" 2>/dev/null
        sleep 2
        
        # Force launchd to restart it
        launchctl kickstart -k "gui/$(id -u)/$LAUNCHD_LABEL" 2>/dev/null
        
        set_fails 0
        log "HARD RESTART: Process killed, launchd should restart"
    fi
fi
