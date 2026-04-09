#!/bin/bash
# ═══════════════════════════════════════════════════
# Disify — Disposable Email Detection Utility
# Uses free Disify API (no key required)
# Usage: disify.sh <email> [--json]
# ═══════════════════════════════════════════════════
set -euo pipefail

usage() {
    echo "Usage: disify.sh <email> [--json]"
    echo "  Checks if an email uses a disposable/temporary domain."
    echo "  --json  Output raw JSON response"
    exit 1
}

[[ $# -lt 1 ]] && usage
[[ "$1" == "-h" || "$1" == "--help" ]] && usage

EMAIL="$1"
JSON_MODE="${2:-}"

# Validate email format (basic)
if ! echo "$EMAIL" | grep -qE '^[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}$'; then
    echo "❌ Invalid email format: $EMAIL" >&2
    exit 1
fi

# Call Disify API
RESPONSE=$(curl -sf "https://disify.com/api/email/$EMAIL" 2>/dev/null)
if [[ -z "$RESPONSE" ]]; then
    echo "❌ Disify API request failed" >&2
    exit 2
fi

if [[ "$JSON_MODE" == "--json" ]]; then
    echo "$RESPONSE"
    exit 0
fi

# Parse response
DISPOSABLE=$(echo "$RESPONSE" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('disposable', False))" 2>/dev/null)
FORMAT=$(echo "$RESPONSE" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('format', False))" 2>/dev/null)
DNS=$(echo "$RESPONSE" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('dns', False))" 2>/dev/null)
DOMAIN=$(echo "$RESPONSE" | python3 -c "import json,sys; d=json.load(sys.stdin); print(d.get('domain', 'unknown'))" 2>/dev/null)

if [[ "$FORMAT" == "False" ]]; then
    echo "❌ Invalid email format"
    exit 1
fi

if [[ "$DNS" == "False" ]]; then
    echo "⚠️  Domain $DOMAIN has no valid DNS records"
    exit 1
fi

if [[ "$DISPOSABLE" == "True" ]]; then
    echo "🔴 DISPOSABLE: $EMAIL (domain: $DOMAIN)"
    exit 3
else
    echo "🟢 CLEAN: $EMAIL (domain: $DOMAIN)"
    exit 0
fi
