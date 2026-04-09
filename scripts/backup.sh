#!/usr/bin/env bash
# ═══════════════════════════════════════════════════
# OPENCLAW BACKUP SCRIPT
# Daily backup of OpenClaw configs, sessions, memory, and workspace
# ═══════════════════════════════════════════════════

set -euo pipefail

# ── Configuration ──
BACKUP_DIR="$HOME/openclaw-backups"
TIMESTAMP=$(date +%Y%m%d-%H%M%S)
BACKUP_NAME="openclaw-backup-${TIMESTAMP}.tar.gz"
BACKUP_PATH="${BACKUP_DIR}/${BACKUP_NAME}"
KEEP_DAYS=30  # Keep backups for 30 days

# ── Hardened paths ──
TAR="/usr/bin/tar"
FIND="/usr/bin/find"
MKDIR="/bin/mkdir"
LS="/bin/ls"

# ── Create backup directory ──
$MKDIR -p "$BACKUP_DIR"

# ── What to backup ──
BACKUP_SOURCES=(
    "$HOME/.openclaw"                                           # OpenClaw config, agents, sessions
    "$HOME/.openclaw/workspace openrouter"                      # Workspace with all project files
)

# ── What to exclude ──
EXCLUDES=(
    --exclude="node_modules"
    --exclude=".git"
    --exclude="*.log"
    --exclude=".DS_Store"
    --exclude="__pycache__"
    --exclude="*.pyc"
    --exclude="venv"
    --exclude=".venv"
)

# ── Run backup ──
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Starting OpenClaw backup..."

$TAR czf "$BACKUP_PATH" "${EXCLUDES[@]}" "${BACKUP_SOURCES[@]}" 2>/dev/null || {
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] ERROR: Backup failed" >&2
    exit 1
}

BACKUP_SIZE=$($LS -lh "$BACKUP_PATH" | awk '{print $5}')
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Backup complete: ${BACKUP_NAME} (${BACKUP_SIZE})"

# ── Clean up old backups ──
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Cleaning backups older than ${KEEP_DAYS} days..."
$FIND "$BACKUP_DIR" -name "openclaw-backup-*.tar.gz" -mtime +${KEEP_DAYS} -delete 2>/dev/null || true

# ── Summary ──
BACKUP_COUNT=$($LS -1 "$BACKUP_DIR"/openclaw-backup-*.tar.gz 2>/dev/null | wc -l | xargs)
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Total backups: ${BACKUP_COUNT}"
echo "[$(date '+%Y-%m-%d %H:%M:%S')] Backup directory: ${BACKUP_DIR}"
