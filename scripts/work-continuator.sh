#!/usr/bin/env bash
# work-continuator.sh — Autonomous work pickup from session-bridge.md
# Runs via cron every 2 hours.
# Checks for "IMMEDIATE TODO" items and spawns work if autonomous.
#
# SAFETY: Only picks up items explicitly marked for autonomous execution.
# Logs everything. Never sends to #home directly.

set -euo pipefail

# ── Constants ────────────────────────────────────────────────────────
readonly BRIDGE_FILE="$HOME/.openclaw/workspace openrouter/memory/session-bridge.md"
readonly LOG_FILE="$HOME/.openclaw/workspace openrouter/logs/work-continuator.log"
readonly STATE_FILE="$HOME/.openclaw/scripts/.work-continuator-state.json"
readonly ALERT_CHANNEL="1476653718953791488"  # #bot-logs

# ── Logging ──────────────────────────────────────────────────────────
log() {
    local level="$1"; shift
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S %Z')"
    echo "[${ts}] [${level}] $*" >> "${LOG_FILE}"
}

# ── State Management ────────────────────────────────────────────────
was_started() {
    local key="$1"
    if [[ ! -f "$STATE_FILE" ]]; then
        return 1
    fi
    python3 -c "
import json
try:
    d = json.load(open('${STATE_FILE}'))
    items = d.get('started', [])
    exit(0 if '${key}' in items else 1)
except:
    exit(1)
" 2>/dev/null
}

mark_started() {
    local key="$1"
    python3 -c "
import json
try:
    d = json.load(open('${STATE_FILE}'))
except:
    d = {}
items = d.get('started', [])
if '${key}' not in items:
    items.append('${key}')
# Keep only last 50 items
d['started'] = items[-50:]
d['last_run'] = $(date +%s)
json.dump(d, open('${STATE_FILE}', 'w'), indent=2)
" 2>/dev/null || true
}

# ── Main Logic ───────────────────────────────────────────────────────
main() {
    log "INFO" "=== Work continuator check started ==="
    
    if [[ ! -f "$BRIDGE_FILE" ]]; then
        log "INFO" "No session-bridge.md found — nothing to do"
        exit 0
    fi
    
    # Check file age — don't process very stale bridges (>24h)
    local age_seconds
    age_seconds="$(python3 -c "
import os, time
print(int(time.time() - os.path.getmtime('${BRIDGE_FILE}')))
" 2>/dev/null || echo 999999)"
    
    if (( age_seconds > 86400 )); then
        log "INFO" "session-bridge.md is >24h old — skipping"
        exit 0
    fi
    
    # Extract IMMEDIATE TODO section
    local todo_section
    todo_section="$(python3 -c "
import re
with open('${BRIDGE_FILE}', 'r') as f:
    content = f.read()

# Look for IMMEDIATE TODO section or autonomous items
patterns = [
    r'##\s*IMMEDIATE\s*TODO.*?(?=\n##|\Z)',
    r'##\s*NEXT\s*SESSION.*?(?=\n##|\Z)',
    r'##\s*AUTONOMOUS.*?(?=\n##|\Z)',
]

found = []
for pattern in patterns:
    matches = re.findall(pattern, content, re.DOTALL | re.IGNORECASE)
    found.extend(matches)

if found:
    print('\n'.join(found))
else:
    print('')
" 2>/dev/null)" || true
    
    if [[ -z "$todo_section" ]]; then
        log "INFO" "No IMMEDIATE TODO or autonomous items found"
        exit 0
    fi
    
    # Extract individual items that are autonomous (not needing AK input)
    local autonomous_items
    autonomous_items="$(echo "$todo_section" | python3 -c "
import sys, re
content = sys.stdin.read()
# Look for lines with checkboxes that aren't checked, containing 'autonomous' or 'no AK input'
lines = content.split('\n')
items = []
for line in lines:
    stripped = line.strip()
    # Unchecked items: - [ ] or * [ ]
    if re.match(r'^[-*]\s*\[\s*\]', stripped):
        # Check if marked autonomous
        lower = stripped.lower()
        if any(kw in lower for kw in ['autonomous', 'no ak input', 'auto:', '[auto]', '(auto)']):
            # Clean up the item text
            text = re.sub(r'^[-*]\s*\[\s*\]\s*', '', stripped)
            items.append(text)

for item in items:
    print(item)
" 2>/dev/null)" || true
    
    if [[ -z "$autonomous_items" ]]; then
        log "INFO" "No autonomous items found in TODO section"
        exit 0
    fi
    
    # Process each autonomous item
    local count=0
    while IFS= read -r item; do
        [[ -z "$item" ]] && continue
        
        # Create a stable key for dedup
        local key
        key="$(echo "$item" | md5 -q 2>/dev/null || echo "$item" | md5sum | cut -d' ' -f1)"
        
        if was_started "$key"; then
            log "INFO" "Item already started: ${item}"
            continue
        fi
        
        log "INFO" "Spawning work for: ${item}"
        
        # Notify #bot-logs about the work being picked up
        openclaw message send \
            --channel discord \
            --target "$ALERT_CHANNEL" \
            --message "🔄 **Work Continuator** auto-picking up: ${item}" \
            --json >/dev/null 2>&1 || {
            log "ERROR" "Failed to notify about work pickup"
        }
        
        # Send to main agent session via system event to handle it
        openclaw system event --message "Work continuator picked up autonomous task: ${item}" \
            2>/dev/null || {
            # Fallback: send as a message to the main agent channel
            log "WARN" "system event not available, using direct message"
            openclaw message send \
                --channel discord \
                --target "$ALERT_CHANNEL" \
                --message "📋 **Auto-task needs attention:** ${item}" \
                --json >/dev/null 2>&1 || true
        }
        
        mark_started "$key"
        count=$((count + 1))
        
        # Don't spawn too many at once
        if (( count >= 3 )); then
            log "INFO" "Rate limit: stopping at 3 items per run"
            break
        fi
    done <<< "$autonomous_items"
    
    log "INFO" "Work continuator finished: ${count} items picked up"
    log "INFO" "=== Work continuator check finished ==="
}

main "$@"
