#!/usr/bin/env bash
#
# backup.sh - back up the WordPress database and, if an rclone service
# exists in compose.yml, the S3 storage. Run as root from the folder that
# holds compose.yml (cron can call it by full path).
#
# Result:
#   backups/db/2026-12-11_031500.tar.gz
#   backups/s3/2026-12-11_031500.tar.gz

# This tool keeps the last KEEP_PER_MONTH backups, plus one per month for each previous month (indefinitely)
KEEP_LAST=14

TIMESTAMP="$(date '+%Y-%m-%d_%H%M%S')"
STAGING_DIR="backups/staging"
CONTAINER_UID="65532"   # user that dhi.io/mysql and dhi.io/rclone run as

set -euo pipefail

cd "$(dirname "$(readlink -f "$0")")"
# export PATH="$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"

log() {
    printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

s3_enabled() {
    docker compose --profile backup config --services | grep -qx rclone
}

backup_db() {
    log "dumping database"
    docker compose run --rm -T mysql-backup

    # A complete mysqldump ends with a "-- Dump completed" line
    local dump
    for dump in "$STAGING_DIR"/db/*.sql; do
        tail -n 1 "$dump" | grep -q '^-- Dump completed' \
            || { log "ERROR: $dump is incomplete"; exit 1; }
    done
}

backup_s3() {
    log "copying S3 storage"
    docker compose run --rm -T rclone
}

# Pack a folder into a .tar.gz owned by root
# package some/source/dir some/other/target.tar.gz
package() {
    local src_dir="$1" tgt="$2"
    log "packing $tgt"
    tar -czf "$tgt.part" --owner=0 --group=0 -C "$src_dir" .
    chmod 640 "$tgt.part"
    mv "$tgt.part" "$tgt"
}

TIMESTAMP="$(date '+%Y-%m-%d_%H%M%S')" # Don't change
prune() {
    local dir="$1" keep_last="$2"
    local -A month_has_backup=()
    local total_backups=0 timestamp path month file

    # Store "timestamp<TAB>path" for each backup, newest first
    backups=$(
        for file in "$dir"/*.tar.gz; do
            [[ -e "$file" ]] || continue
            if [[ "$(basename "$file")" =~ ([0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}) ]]; then
                printf '%s\t%s\n' "${BASH_REMATCH[1]}" "$file"
            fi
        done | sort -r
    )

    while IFS=$'\t' read -r timestamp path; do
        month="${timestamp:0:7}"    # YYYY-MM
        total_backups=$((total_backups + 1))

        # Always keep the newest $keep_last files
        if (( total_backups <= keep_last )); then
            month_has_backup[$month]=1
            continue
        fi

        # Older files: keep the newest file of each month not yet covered
        if [[ -z "${month_has_backup[$month]:-}" ]]; then
            month_has_backup[$month]=1
            continue
        fi

        echo "Removing: $path"
        rm -f -- "$path"
    done <<< "$backups"
}

log "backup $TIMESTAMP started"
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR/db" "$STAGING_DIR/s3" backups/db backups/s3
chown -R "$CONTAINER_UID:$CONTAINER_UID" "$STAGING_DIR"

log "stopping wordpress"
docker compose stop wordpress
trap 'log "backup FAILED"; docker compose start wordpress' EXIT

backup_db
if s3_enabled; then
    backup_s3
else
    log "no rclone service in compose.yml, skipping S3"
fi

log "starting wordpress"
docker compose start wordpress
trap 'log "backup FAILED"' EXIT

package "$STAGING_DIR/db" "backups/db/$TIMESTAMP.tar.gz"
prune backups/db "$KEEP_LAST"

if s3_enabled; then
    package "$STAGING_DIR/s3" "backups/s3/$TIMESTAMP.tar.gz"
    prune backups/s3 "$KEEP_LAST"
fi

rm -rf "$STAGING_DIR"
trap - EXIT
log "backup $TIMESTAMP complete"
