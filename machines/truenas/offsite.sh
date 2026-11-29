#!/usr/bin/env bash
# Off-site backup of `slow` to B2 with restic, daily from a TrueNAS cron job.
# See docs/src/backups.md#off-site; installed per machines/truenas.md#off-site.
#
# Files come from a fresh `@offsite` snapshot, zvols from their newest
# replication snapshot (an extra snapshot on a replication target breaks
# the next incremental). restic runs from its image: nothing on the host.
set -euo pipefail

D=/mnt/slow/offsite
IMAGE=restic/restic:0.18.1
FILES=(k8s-csi ha-backups)   # datasets under slow; each users/<name>/files added below
# zvols to skip, by lab:pvc: monitoring history, large and rewritten daily
SKIP_PVCS=" monitoring/vmsingle-vm monitoring/server-volume-victoria-logs-server-0 "
PROM=/mnt/slow/node-exporter/offsite.prom
mounts=()

exec 9>"$D/lock"
flock -n 9 || { echo "already running" >&2; exit 1; }

# AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, RESTIC_PASSWORD, RESTIC_REPOSITORY,
# OFFSITE_EXCLUDE (directories under k8s-csi to skip, space-separated)
set -a; . "$D/env"; set +a

r() {
  docker run --rm -i --hostname truenas \
    -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY -e RESTIC_PASSWORD -e RESTIC_REPOSITORY \
    -v "$D/cache:/cache" "${mounts[@]}" "$IMAGE" --cache-dir /cache "$@"
}

failed=0
fail() { echo "FAILED: $*" >&2; failed=1; }

for u in $(zfs list -H -o name -r slow/users | grep '/files$'); do FILES+=("${u#slow/}"); done

cleanup() { for ds in "${FILES[@]}"; do zfs destroy "slow/$ds@offsite" 2>/dev/null || true; done; }
trap cleanup EXIT
cleanup

# Files. A stable path per dataset (/data/<dataset>) so restic finds the parent
# snapshot and `forget` groups runs together.
for ds in "${FILES[@]}"; do
  snap="/mnt/slow/$ds/.zfs/snapshot/offsite"
  # ls triggers the automount the bind needs
  { zfs snapshot "slow/$ds@offsite" && ls "$snap" >/dev/null; } || { fail "$ds: snapshot"; continue; }
  mounts=(-v "$snap:/data/$ds:ro")
  excludes=()
  if [ "$ds" = k8s-csi ]; then
    for x in ${OFFSITE_EXCLUDE:-}; do excludes+=(--exclude "/data/k8s-csi/$x"); done
  fi
  r backup --quiet --tag "dataset=$ds" "${excludes[@]}" "/data/$ds" || fail "$ds"
done
mounts=()

# zvols. A failed `zfs send` still leaves restic a snapshot of a short stream:
# forget it.
out=$(mktemp)
for z in $(zfs list -H -o name -t volume -r slow/fast-replica); do
  pvc=$(zfs get -H -o value lab:pvc "$z")
  [[ "$SKIP_PVCS" == *" $pvc "* ]] && continue
  s=$(zfs list -H -t snapshot -o name -s creation -d1 "$z" | tail -1)
  [ -n "$s" ] || { fail "$z: no snapshot"; continue; }
  set +e
  zfs send "$s" | r backup --quiet --json --stdin --stdin-filename "${z##*/}.zfs" \
    --tag "pvc=$pvc" --tag "zfs=${s#*@}" >"$out"
  st=("${PIPESTATUS[@]}")
  set -e
  if [ "${st[0]}" != 0 ]; then
    id=$(sed -n 's/.*"snapshot_id":"\([0-9a-f]*\)".*/\1/p' "$out")
    [ -z "$id" ] || r forget "$id" >/dev/null || true
    fail "$z: zfs send"
  elif [ "${st[1]}" != 0 ]; then
    fail "$z: restic"
  fi
done
rm -f "$out"

# Deleted data still survives 30 days in the bucket (Object Lock).
r forget --quiet --keep-daily 30 --keep-monthly 12 --prune || fail "forget/prune"

[ "$failed" = 0 ] || exit 1
echo "nas_offsite_last_success_timestamp_seconds $(date +%s)" >"$PROM.tmp" && mv "$PROM.tmp" "$PROM"
