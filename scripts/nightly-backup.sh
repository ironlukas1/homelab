#!/bin/sh
# Back up the homelab to the NAS.
#
# Included: every service config, Vaultwarden, and the full Immich library.
# Excluded: the Jellyfin media library and torrent downloads (data/, 183G),
# the *arr working trees and Navidrome music. Those are large and replaceable;
# the config and the photos are what would actually be painful to lose.
#
# Each target is independent: if one is unreachable (NAS full, second target powered
# off) it is logged and skipped, and the other still gets a copy.
set -u
umask 077   # dumps hold password and photo databases: owner-only

SRC=/home/admin/homelab
DUMPS="$SRC/_dumps"
LOG=/var/log/homelab-backup.log

# "mountpoint destination" pairs.
TARGETS="
/mnt/nas /mnt/nas/Backups/homelab
"

log() { echo "$(date -Iseconds) $*" >> "$LOG"; }

mkdir -p "$DUMPS" || { log "ERROR cannot create $DUMPS"; exit 1; }

log "starting"

# --- consistent database snapshots -------------------------------------------
# rsync of a live database gives a torn copy. Immich's metadata (albums, faces,
# people) lives in postgres, and Vaultwarden is SQLite in WAL mode -- copying
# those files while they are being written can produce something that will not
# restore. Both dumps land inside $SRC so the rsync below picks them up.

# Dumps are dated and rotated rather than overwritten. The file sync is a
# mirror, so a fixed filename would give exactly one version: a corrupted
# database would overwrite the last good dump and the mirror would faithfully
# copy the corruption to the targets. Seven days of both dumps costs ~170MB.
STAMP=$(date +%Y-%m-%d)
KEEP=7

if [ -f "$SRC/immich/.env" ]; then
    DB_USER=$(grep -E '^DB_USERNAME=' "$SRC/immich/.env" | cut -d= -f2-)
    DB_NAME=$(grep -E '^DB_DATABASE_NAME=' "$SRC/immich/.env" | cut -d= -f2-)
    if docker exec immich_postgres pg_dump -U "$DB_USER" -d "$DB_NAME" 2>>"$LOG" \
        | gzip > "$DUMPS/immich-postgres-$STAMP.sql.gz"; then
        log "immich pg_dump ok ($(du -h "$DUMPS/immich-postgres-$STAMP.sql.gz" | cut -f1))"
    else
        log "WARN immich pg_dump FAILED"
        rm -f "$DUMPS/immich-postgres-$STAMP.sql.gz"
    fi
fi

if [ -f "$SRC/vaultwarden/data/db.sqlite3" ]; then
    # .backup uses SQLite's online backup API, which is WAL-safe and read-only
    # against the live database.
    if sqlite3 "$SRC/vaultwarden/data/db.sqlite3" ".backup '$DUMPS/vaultwarden-$STAMP.sqlite3'" 2>>"$LOG"; then
        log "vaultwarden sqlite snapshot ok ($(du -h "$DUMPS/vaultwarden-$STAMP.sqlite3" | cut -f1))"
    else
        log "WARN vaultwarden sqlite snapshot FAILED"
        rm -f "$DUMPS/vaultwarden-$STAMP.sqlite3"
    fi
fi

# n8n holds Big G (agent config, credentials, memory) and every workflow; same snapshot as Vaultwarden.
if [ -f "$SRC/n8n/data/database.sqlite" ]; then
    if sqlite3 "$SRC/n8n/data/database.sqlite" ".backup '$DUMPS/n8n-$STAMP.sqlite'" 2>>"$LOG"; then
        log "n8n sqlite snapshot ok ($(du -h "$DUMPS/n8n-$STAMP.sqlite" | cut -f1))"
    else
        log "WARN n8n sqlite snapshot FAILED"
        rm -f "$DUMPS/n8n-$STAMP.sqlite"
    fi
fi

# online-firma SQLite snapshot (WAL-safe, same as Vaultwarden/n8n).
if [ -f "$SRC/online-firma/data/online-firma.db" ]; then
    if sqlite3 "$SRC/online-firma/data/online-firma.db" ".backup '$DUMPS/online-firma-$STAMP.sqlite3'" 2>>"$LOG"; then
        log "online-firma sqlite snapshot ok ($(du -h "$DUMPS/online-firma-$STAMP.sqlite3" | cut -f1))"
    else
        log "WARN online-firma sqlite snapshot FAILED"
        rm -f "$DUMPS/online-firma-$STAMP.sqlite3"
    fi
fi

# Keep the newest $KEEP of each, drop the rest.
for pattern in "immich-postgres-*.sql.gz" "vaultwarden-*.sqlite3" "n8n-*.sqlite" "online-firma-*.sqlite3"; do
    # shellcheck disable=SC2012
    ls -1t "$DUMPS"/$pattern 2>/dev/null | tail -n +$((KEEP + 1)) | while read -r old; do
        rm -f "$old" && log "pruned $(basename "$old")"
    done
done

# --- file sync ---------------------------------------------------------------
sync_to() { # sync_to <mountpoint> <dest>
    mnt=$1; dest=$2

    # If the target is unreachable the mountpoint is just an empty directory.
    # Writing into it would silently fill the local disk and look like a
    # successful backup.
    if ! mountpoint -q "$mnt"; then
        log "ERROR $mnt not mounted - attempting remount"
        mount "$mnt" 2>>"$LOG" || { log "ERROR $mnt remount failed, skipping"; return 1; }
    fi
    mkdir -p "$dest" || { log "ERROR cannot create $dest, skipping"; return 1; }

    rsync -a --delete --no-specials \
        --exclude='/data/' \
        --exclude='/media_automation/' \
        --exclude='/navidrome/' \
        --exclude='/jellyfin/cache/' \
        --exclude='/jellyfin/config/metadata/People/' \
        --exclude='/monitoring/prometheus/data/' \
        --exclude='/immich/postgres/' \
        --exclude='/mail/data/mail-state/spool-postfix/' \
        --exclude='*.sock' \
        --exclude='/minecraft/data/config/spark/tmp-client/' \
        --exclude='/minecraft-atm10/data/config/spark/tmp-client/' \
        "$SRC/" "$dest/homelab/" >>"$LOG" 2>&1
    rc_homelab=$?

    # System config: fstab, docker daemon settings, cron jobs.
    rsync -a --delete /etc/ "$dest/etc/" >>"$LOG" 2>&1
    rc_etc=$?

    # A dated manifest makes it obvious at a glance whether backups are still running.
    {
        echo "host: $(hostname)"
        echo "date: $(date -Iseconds)"
        echo "homelab rsync rc: $rc_homelab"
        echo "etc rsync rc: $rc_etc"
        echo "size on target: $(du -sh "$dest" 2>/dev/null | cut -f1)"
        echo "immich db dump: $(ls -1t "$DUMPS"/immich-postgres-*.sql.gz 2>/dev/null | head -1 | xargs -r basename)"
        echo "vaultwarden db: $(ls -1t "$DUMPS"/vaultwarden-*.sqlite3 2>/dev/null | head -1 | xargs -r basename)"
        echo "online-firma db: $(ls -1t "$DUMPS"/online-firma-*.sqlite3 2>/dev/null | head -1 | xargs -r basename)"
        echo "HA backups:"
        ls -1 "$dest/homelab/homeassistant/config/backups" 2>/dev/null | tail -10
    } > "$dest/LAST_BACKUP.txt" 2>/dev/null

    log "finished $mnt homelab=$rc_homelab etc=$rc_etc"
    { [ "$rc_homelab" -eq 0 ] || [ "$rc_homelab" -eq 24 ]; } && [ "$rc_etc" -eq 0 ]
}

echo "$TARGETS" | while read -r mnt dest; do
    [ -n "$mnt" ] || continue
    sync_to "$mnt" "$dest"
done

log "all targets done"
