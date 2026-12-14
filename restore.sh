#!/usr/bin/env bash
#
# restore.sh - restore S3 storage and/or the WordPress database from backups
# made by backup.sh. Run as root from the folder that holds compose.yml.
#
# Usage:
#   ./restore.sh -s3 backups/s3/<timestamp>.tar.gz
#   ./restore.sh -db backups/db/<timestamp>.tar.gz
#   ./restore.sh -s3 backups/s3/<timestamp>.tar.gz -db backups/db/<timestamp>.tar.gz
#
# WARNING: syncing S3 deletes any object not in the S3 backup, and restoring
# the database replaces it. S3 is restored first, then the database.

set -euo pipefail
shopt -s nullglob # unmatched globs expand to nothing

cd "$(dirname "$(readlink -f "$0")")"

usage() {
    echo "usage: $0 [-s3 <s3 backup .tar.gz>] [-db <db backup .tar.gz>]" >&2
    exit 1
}

RESTORE_DB=""
RESTORE_S3=""
while [[ $# -gt 0 ]]; do
    case "$1" in
        -db) [[ $# -ge 2 ]] || usage; RESTORE_DB="$(readlink -f "$2")"; shift 2 ;;
        -s3) [[ $# -ge 2 ]] || usage; RESTORE_S3="$(readlink -f "$2")"; shift 2 ;;
        *) usage ;;
    esac
done
[[ -n "$RESTORE_DB" || -n "$RESTORE_S3" ]] || usage

STAGING_DIR="backups/staging"
CONTAINER_UID="65532"   # user that dhi.io/mysql and dhi.io/rclone run as

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

fail() {
    log "ERROR: $*"
    exit 1
}

confirm() {
    local answer
    read -r -p "$1 Type 'yes' to continue: " answer
    [[ "$answer" == "yes" ]]
}

[[ -z "$RESTORE_DB" || -f "$RESTORE_DB" ]] || fail "not a file: $RESTORE_DB"
[[ -z "$RESTORE_S3" || -f "$RESTORE_S3" ]] || fail "not a file: $RESTORE_S3"

log "staging backups before restore"
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
if [[ -n "$RESTORE_DB" ]]; then
    mkdir -p "$STAGING_DIR/db"
    tar -xzf "$RESTORE_DB" -C "$STAGING_DIR/db"
fi
if [[ -n "$RESTORE_S3" ]]; then
    mkdir -p "$STAGING_DIR/s3"
    tar -xzf "$RESTORE_S3" -C "$STAGING_DIR/s3"
    chown -R "$CONTAINER_UID:$CONTAINER_UID" "$STAGING_DIR/s3"
fi

# Fail fast if an archive is damaged or passed to the wrong flag
log "checking backups before restore"
if [[ -n "$RESTORE_DB" ]]; then
    dumps=("$STAGING_DIR"/db/*.sql)
    (( ${#dumps[@]} == 1 )) \
        || fail "$RESTORE_DB should contain one .sql dump, found ${#dumps[@]}"
    DUMP="${dumps[0]}"
    tail -n 1 "$DUMP" | grep -q '^-- Dump completed' \
        || fail "$DUMP is incomplete dump file"
fi
if [[ -n "$RESTORE_S3" ]]; then
    [[ -z "$(find "$STAGING_DIR/s3" -mindepth 1 -maxdepth 1 -type f)" ]] \
        || fail "$RESTORE_S3 expected to contain only bucket folders"
    [[ -n "$(find "$STAGING_DIR/s3" -mindepth 1 -maxdepth 1 -type d)" ]] \
        || fail "$RESTORE_S3 contains no bucket folders"
fi
if [[ -n "$RESTORE_DB" && -n "$RESTORE_S3" ]]; then
    # Compare timestamps
    db_ts="$(basename "$RESTORE_DB" .tar.gz)"
    s3_ts="$(basename "$RESTORE_S3" .tar.gz)"
    if [[ "$db_ts" != "$s3_ts" ]]; then
        log "WARNING: timestamps differ ($db_ts and $s3_ts)."
    fi
fi

# Confirmation
log "Confirmation"
if [[ -n "$RESTORE_S3" ]]; then
    docker compose up -d rustfs
    log "s3 storage restore dry-run"
    docker compose run --rm -T rclone sync /data rustfs: --dry-run -v
    log "s3 restore will replace bucket data base with $RESTORE_S3"
fi
if [[ -n "$RESTORE_DB" ]]; then
    log "db restore will replace Wordpress data base with $RESTORE_DB"
fi

if ! confirm "Ready to restore."; then
    log "Aborted."
    exit 1
fi

if [[ -n "$RESTORE_S3" ]]; then
    log "starting rustfs"
    docker compose up -d rustfs

    log "dry-run S3 sync"
    docker compose run --rm -T rclone sync /data rustfs: --dry-run -v

    log "stopping wordpress"
    docker compose stop wordpress
    trap 'log "RESTORE FAILED. Try again or restart Wordpress."' ERR

    log "syncing S3 storage"
    docker compose run --rm -T rclone sync /data rustfs:
    trap - ERR
fi

if [[ -n "$RESTORE_DB" ]]; then
    log "stopping wordpress"
    docker compose stop wordpress
    trap 'log "RESTORE FAILED. Try again or restart Wordpress."' ERR

    log "ensuring user exists"
    docker compose run --rm -T db-init

    log "recreating empty database"
    docker compose exec -T db bash -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" -e "DROP DATABASE IF EXISTS \`$WORDPRESS_DB_NAME\`; CREATE DATABASE \`$WORDPRESS_DB_NAME\`;"'

    log "loading $DUMP"
    docker compose exec -T db bash -c 'mysql -uroot -p"$MYSQL_ROOT_PASSWORD" "$WORDPRESS_DB_NAME"' < "$DUMP"
    trap - ERR
fi

log "starting wordpress"
docker compose up -d wordpress

rm -rf "$STAGING_DIR"
log "restore complete"
