#!/bin/bash
# =============================================================================
# Workaround for docker/for-mac#7827 - Credential persistence bug
#
# Docker sandbox stores credentials in container filesystem instead of
# persistent volume. This script syncs credentials between ~/.claude and
# a mounted backup volume at /claude-creds-backup.
#
# Behavior:
#   - If backup has credentials and ~/.claude is empty: restore from backup
#   - If ~/.claude has credentials and backup is empty: create backup
#   - If both have credentials: use ~/.claude (prefer local)
#
# The script is sourced from .bashrc/.profile so runs on each shell start.
#
# TODO: Remove when docker/for-mac#7827 is fixed
# =============================================================================

BACKUP_DIR="/claude-creds-backup"
CLAUDE_DIR="$HOME/.claude"
MARKER_FILE="$BACKUP_DIR/.credential-sync-initialized"

# Only run if backup volume is mounted
if [ ! -d "$BACKUP_DIR" ]; then
    return 0 2>/dev/null || exit 0
fi

# Silent operation - don't spam console
sync_credentials() {
    local backup_creds="$BACKUP_DIR/.claude"

    # Check if backup has credentials (look for .credentials file)
    local backup_has_creds=false
    if [ -f "$backup_creds/.credentials" ] || [ -f "$backup_creds/credentials.json" ]; then
        backup_has_creds=true
    fi

    # Check if local has credentials
    local local_has_creds=false
    if [ -f "$CLAUDE_DIR/.credentials" ] || [ -f "$CLAUDE_DIR/credentials.json" ]; then
        local_has_creds=true
    fi

    if [ "$backup_has_creds" = true ] && [ "$local_has_creds" = false ]; then
        # Restore from backup
        mkdir -p "$CLAUDE_DIR"
        cp -a "$backup_creds/." "$CLAUDE_DIR/" 2>/dev/null
    elif [ "$backup_has_creds" = false ] && [ "$local_has_creds" = true ]; then
        # Backup local credentials
        mkdir -p "$backup_creds"
        cp -a "$CLAUDE_DIR/." "$backup_creds/" 2>/dev/null
        touch "$MARKER_FILE"
    fi
    # If both have creds, prefer local (do nothing)
}

# Only sync once per shell session to avoid overhead
if [ -z "$_CREDENTIAL_SYNC_DONE" ]; then
    sync_credentials
    export _CREDENTIAL_SYNC_DONE=1
fi
