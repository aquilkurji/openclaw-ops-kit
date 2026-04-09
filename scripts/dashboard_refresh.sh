#!/bin/bash
# Auto-refresh dashboard data every 5 seconds
WS="$HOME/.openclaw/workspace openrouter"
while true; do
  bash "$WS/scripts/dashboard_data.sh" > /dev/null 2>&1
  cp "$WS/scripts/dashboard_data.json" "$WS/dashboard_data.json" 2>/dev/null
  sleep 5
done
