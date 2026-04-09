#!/bin/bash
# ELYVOX One-Click Restore
# Usage: ~/.openclaw/scripts/restore.sh [snapshot-name]
# No args = restore from latest backup

set -e

BACKUP_DIR="$HOME/.openclaw-backup"
OPENCLAW_DIR="$HOME/.openclaw"

# Determine source
if [ -n "$1" ]; then
    SOURCE="$BACKUP_DIR/snapshots/$1"
else
    SOURCE="$BACKUP_DIR/latest"
fi

# Resolve symlink
SOURCE=$(readlink -f "$SOURCE" 2>/dev/null || echo "$SOURCE")

if [ ! -d "$SOURCE" ]; then
    echo "❌ No backup found at: $SOURCE"
    echo ""
    echo "Available snapshots:"
    ls -1 "$BACKUP_DIR/snapshots/" 2>/dev/null || echo "  (none)"
    echo ""
    echo "Checking .openclaw-old fallback..."
    if [ -d "$HOME/.openclaw-old/workspace" ]; then
        echo "✅ Found .openclaw-old — using as fallback"
        SOURCE="$HOME/.openclaw-old"
        # Different structure for .openclaw-old
        FALLBACK=true
    else
        echo "❌ No .openclaw-old either. Cannot restore."
        exit 1
    fi
fi

echo "🔧 ELYVOX Restore"
echo "   Source: $SOURCE"
echo ""

# Stop gateway gracefully
echo "⏹  Stopping gateway..."
openclaw gateway stop 2>/dev/null || true
sleep 2

if [ "$FALLBACK" = true ]; then
    # Restore from .openclaw-old (flat structure)
    echo "📁 Restoring workspace from .openclaw-old..."
    cp -R "$SOURCE/workspace/"* "$OPENCLAW_DIR/workspace/" 2>/dev/null
    
    echo "⚙️  Restoring config..."
    cp "$SOURCE/openclaw.json" "$OPENCLAW_DIR/openclaw.json" 2>/dev/null
    
    echo "📋 Restoring cron..."
    cp "$SOURCE/cron/jobs.json" "$OPENCLAW_DIR/cron/jobs.json" 2>/dev/null
    
    echo "🔧 Restoring scripts..."
    mkdir -p "$OPENCLAW_DIR/scripts"
    cp -R "$SOURCE/scripts/"* "$OPENCLAW_DIR/scripts/" 2>/dev/null
    
    echo "🧠 Restoring memory databases..."
    cp "$SOURCE/memory/main.sqlite" "$OPENCLAW_DIR/memory/main.sqlite" 2>/dev/null
    cp -R "$SOURCE/memory/lancedb" "$OPENCLAW_DIR/memory/" 2>/dev/null
else
    # Restore from backup snapshot (our structure)
    echo "📁 Restoring workspace..."
    rm -rf "$OPENCLAW_DIR/workspace"
    cp -R "$SOURCE/workspace" "$OPENCLAW_DIR/workspace"
    
    echo "⚙️  Restoring config..."
    cp "$SOURCE/openclaw.json" "$OPENCLAW_DIR/openclaw.json"
    
    echo "📋 Restoring cron..."
    mkdir -p "$OPENCLAW_DIR/cron"
    cp "$SOURCE/cron-jobs.json" "$OPENCLAW_DIR/cron/jobs.json"
    
    echo "🔧 Restoring scripts..."
    mkdir -p "$OPENCLAW_DIR/scripts"
    cp -R "$SOURCE/scripts/"* "$OPENCLAW_DIR/scripts/" 2>/dev/null
    
    echo "🧠 Restoring memory databases..."
    mkdir -p "$OPENCLAW_DIR/memory"
    cp "$SOURCE/memory/main.sqlite" "$OPENCLAW_DIR/memory/main.sqlite" 2>/dev/null
    cp -R "$SOURCE/memory/lancedb" "$OPENCLAW_DIR/memory/" 2>/dev/null
    
    echo "🤖 Restoring agents..."
    cp -R "$SOURCE/agents/"* "$OPENCLAW_DIR/agents/" 2>/dev/null
fi

# Make scripts executable
chmod +x "$OPENCLAW_DIR/scripts/"*.sh 2>/dev/null

# Start gateway
echo "▶️  Starting gateway..."
openclaw gateway start 2>/dev/null || openclaw gateway restart 2>/dev/null

echo ""
echo "✅ ELYVOX restored from: $(basename $SOURCE)"
echo "   Gateway starting — Sherlock will be online in ~10 seconds."
echo ""
echo "   Verify: openclaw gateway status"
