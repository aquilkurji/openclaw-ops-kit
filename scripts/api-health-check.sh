#!/usr/bin/env bash
#
# API Health Checker
# Verifies all public APIs are responding with valid data
# Usage: api-health-check.sh [--json]

set -euo pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
BOLD='\033[1m'
NC='\033[0m' # No Color

# Flags
JSON_OUTPUT=false
if [[ "${1:-}" == "--json" ]]; then
    JSON_OUTPUT=true
fi

# Counters
TOTAL=0
WORKING=0
DEGRADED=0
DEAD=0

# JSON results array
declare -a JSON_RESULTS=()

# Check if jq is available
if ! command -v jq &> /dev/null; then
    echo "Error: jq is required for JSON parsing. Install with: brew install jq" >&2
    exit 2
fi

#
# check_api <category> <name> <url> <validation_command>
#
check_api() {
    local category="$1"
    local name="$2"
    local url="$3"
    local validation="$4"
    local headers="${5:-}"
    
    TOTAL=$((TOTAL + 1))
    
    local status="working"
    local icon="✅"
    local color="$GREEN"
    local response
    local http_code
    local error_msg=""
    
    # Execute curl and capture response + HTTP code separately
    local body_file=$(mktemp)
    local http_code
    
    # Build curl command with separate body and status code outputs
    local curl_exit=0
    if [[ -n "$headers" ]]; then
        http_code=$(curl -s -m 10 -w '%{http_code}' -H "$headers" -o "$body_file" "$url" 2>/dev/null) || curl_exit=$?
    else
        http_code=$(curl -s -m 10 -w '%{http_code}' -o "$body_file" "$url" 2>/dev/null) || curl_exit=$?
    fi
    
    if [[ $curl_exit -eq 0 ]]; then
        local body=$(cat "$body_file")
        rm -f "$body_file"
        
        # Check HTTP code
        if [[ "$http_code" != "200" ]]; then
            status="degraded"
            icon="⚠️"
            color="$YELLOW"
            error_msg="HTTP $http_code"
            DEGRADED=$((DEGRADED + 1))
        else
            # Validate response data
            if ! echo "$body" | eval "$validation" &>/dev/null; then
                status="degraded"
                icon="⚠️"
                color="$YELLOW"
                error_msg="Invalid response structure"
                DEGRADED=$((DEGRADED + 1))
            else
                WORKING=$((WORKING + 1))
            fi
        fi
    else
        status="dead"
        icon="❌"
        color="$RED"
        error_msg="Connection failed or timeout"
        DEAD=$((DEAD + 1))
        rm -f "$body_file"
    fi
    
    # Output
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        local json_entry=$(jq -n \
            --arg cat "$category" \
            --arg name "$name" \
            --arg url "$url" \
            --arg status "$status" \
            --arg error "$error_msg" \
            '{category: $cat, name: $name, url: $url, status: $status, error: $error}')
        JSON_RESULTS+=("$json_entry")
    else
        printf "${color}${icon} ${BOLD}%-20s${NC} ${color}%s${NC}" "$name" "$status"
        if [[ -n "$error_msg" ]]; then
            printf " ${color}($error_msg)${NC}"
        fi
        printf "\n"
    fi
}

#
# print_category <name>
#
print_category() {
    if [[ "$JSON_OUTPUT" == "false" ]]; then
        echo ""
        printf "${BLUE}${BOLD}━━━ %s ━━━${NC}\n" "$1"
    fi
}

#
# check_api_post <category> <name> <url> <post_data> <validation_command>
#
check_api_post() {
    local category="$1"
    local name="$2"
    local url="$3"
    local post_data="$4"
    local validation="$5"
    
    TOTAL=$((TOTAL + 1))
    
    local status="working"
    local icon="✅"
    local color="$GREEN"
    local error_msg=""
    local body_file=$(mktemp)
    local http_code
    
    local curl_exit=0
    http_code=$(curl -s -m 10 -w '%{http_code}' -X POST -d "$post_data" -o "$body_file" "$url" 2>/dev/null) || curl_exit=$?
    
    if [[ $curl_exit -eq 0 ]]; then
        local body=$(cat "$body_file")
        rm -f "$body_file"
        
        if [[ "$http_code" != "200" ]]; then
            status="degraded"
            icon="⚠️"
            color="$YELLOW"
            error_msg="HTTP $http_code"
            DEGRADED=$((DEGRADED + 1))
        else
            if ! echo "$body" | eval "$validation" &>/dev/null; then
                status="degraded"
                icon="⚠️"
                color="$YELLOW"
                error_msg="Invalid response structure"
                DEGRADED=$((DEGRADED + 1))
            else
                WORKING=$((WORKING + 1))
            fi
        fi
    else
        status="dead"
        icon="❌"
        color="$RED"
        error_msg="Connection failed or timeout"
        DEAD=$((DEAD + 1))
        rm -f "$body_file"
    fi
    
    if [[ "$JSON_OUTPUT" == "true" ]]; then
        local json_entry=$(jq -n \
            --arg cat "$category" \
            --arg name "$name" \
            --arg url "$url" \
            --arg status "$status" \
            --arg error "$error_msg" \
            '{category: $cat, name: $name, url: $url, status: $status, error: $error}')
        JSON_RESULTS+=("$json_entry")
    else
        printf "${color}${icon} ${BOLD}%-20s${NC} ${color}%s${NC}" "$name" "$status"
        if [[ -n "$error_msg" ]]; then
            printf " ${color}($error_msg)${NC}"
        fi
        printf "\n"
    fi
}

# ============================================================
# API Checks
# ============================================================

print_category "Crypto"
check_api "Crypto" "CoinGecko" \
    "https://api.coingecko.com/api/v3/simple/price?ids=bitcoin&vs_currencies=usd" \
    "jq -e '.bitcoin' >/dev/null"

check_api "Crypto" "Coinpaprika" \
    "https://api.coinpaprika.com/v1/tickers/btc-bitcoin" \
    "jq -e '.name' >/dev/null"

check_api "Crypto" "CryptoCompare" \
    "https://min-api.cryptocompare.com/data/price?fsym=BTC&tsyms=USD" \
    "jq -e '.USD' >/dev/null"

print_category "Security"
check_api "Security" "HIBP Passwords" \
    "https://api.pwnedpasswords.com/range/5BAA6" \
    "grep -q ':' "

check_api "Security" "Disify" \
    "https://www.disify.com/api/email/test@guerrillamail.com" \
    "jq -e '.disposable' >/dev/null"

check_api "Security" "Kickbox" \
    "https://open.kickbox.com/v1/disposable/guerrillamail.com" \
    "jq -e '.disposable' >/dev/null"

# URLhaus (abuse.ch) — requires auth as of March 2026, skipped

print_category "Knowledge"
check_api "Knowledge" "Free Dictionary" \
    "https://api.dictionaryapi.dev/api/v2/entries/en/test" \
    "jq -e 'if type == \"array\" then true else false end' >/dev/null"

check_api "Knowledge" "FBI Wanted" \
    "https://api.fbi.gov/wanted/v1/list" \
    "jq -e '.total' >/dev/null"

print_category "Briefing"
check_api "Briefing" "IPify" \
    "https://api.ipify.org?format=json" \
    "jq -e '.ip' >/dev/null"

check_api "Briefing" "OpenSky" \
    "https://opensky-network.org/api/states/all?lamin=45&lomin=5&lamax=48&lomax=11" \
    "jq -e '.states' >/dev/null"

check_api "Briefing" "Sunrise/Sunset" \
    "https://api.sunrise-sunset.org/json?lat=-1.2921&lng=36.8219" \
    "jq -e '.status == \"OK\"' >/dev/null"

print_category "Intelligence"
check_api "Intelligence" "Launch Library 2" \
    "https://ll.thespacedevs.com/2.2.0/launch/upcoming/?limit=1&format=json" \
    "jq -e '.results' >/dev/null"

check_api "Intelligence" "UK Carbon" \
    "https://api.carbonintensity.org.uk/intensity" \
    "jq -e '.data' >/dev/null"

check_api "Intelligence" "Nager.Date" \
    "https://date.nager.at/api/v3/PublicHolidays/2026/KE" \
    "jq -e 'if type == \"array\" then true else false end' >/dev/null"

check_api "Intelligence" "USGS Earthquake" \
    "https://earthquake.usgs.gov/earthquakes/feed/v1.0/summary/significant_month.geojson" \
    "jq -e '.features' >/dev/null"

print_category "Media"
check_api "Media" "icanhazdadjoke" \
    "https://icanhazdadjoke.com/" \
    "jq -e '.joke' >/dev/null" \
    "Accept: application/json"

check_api "Media" "Federal Register" \
    "https://www.federalregister.gov/api/v1/documents.json?per_page=1" \
    "jq -e '.results' >/dev/null"

# ============================================================
# Summary
# ============================================================

if [[ "$JSON_OUTPUT" == "true" ]]; then
    # Print JSON output
    printf '{\n'
    printf '  "timestamp": "%s",\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    printf '  "summary": {\n'
    printf '    "total": %d,\n' "$TOTAL"
    printf '    "working": %d,\n' "$WORKING"
    printf '    "degraded": %d,\n' "$DEGRADED"
    printf '    "dead": %d\n' "$DEAD"
    printf '  },\n'
    printf '  "results": [\n'
    
    # Print results
    for i in "${!JSON_RESULTS[@]}"; do
        printf '    %s' "${JSON_RESULTS[$i]}"
        if [[ $i -lt $((${#JSON_RESULTS[@]} - 1)) ]]; then
            printf ','
        fi
        printf '\n'
    done
    
    printf '  ]\n'
    printf '}\n'
else
    echo ""
    printf "${BLUE}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
    printf "${BOLD}Summary:${NC}\n"
    printf "  Total APIs:    %d\n" "$TOTAL"
    printf "  ${GREEN}✅ Working:${NC}    %d\n" "$WORKING"
    printf "  ${YELLOW}⚠️  Degraded:${NC}   %d\n" "$DEGRADED"
    printf "  ${RED}❌ Dead:${NC}       %d\n" "$DEAD"
    printf "${BLUE}${BOLD}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}\n"
fi

# Exit with error if any APIs are dead
if [[ $DEAD -gt 0 ]]; then
    exit 1
fi

exit 0
