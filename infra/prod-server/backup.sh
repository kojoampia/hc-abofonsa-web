#!/bin/bash
# Nightly MongoDB backup, invoked from root's crontab alongside the existing cert-renewal entry
# (see ../PRODUCTION_DEPLOYMENT_PLAN.md). This server has no prior Mongo backup convention — this
# establishes one, the same way the sibling app added the first Postgres one.
#
# Backs up the database AND the uploaded media: the two are useless apart. A restored database
# whose images are gone renders a site full of placeholders, and orphaned image files with no
# documents referencing them are unrecoverable content.
set -euo pipefail
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")"

mkdir -p backups
chmod 700 backups
stamp="$(date +%F)"

# Files get their final name only when both are complete, so a failed run never looks like a backup.
db="backups/.abofonsa.partial"
media="backups/.abofonsa_media.partial"
trap 'rm -f "$db" "$media"' EXIT

# --archive streams to stdout rather than writing a dump directory inside the container, which
# matters because the API container's filesystem is read-only and mongo's is not ours to litter.
#
# The password is passed on stdin, inside the container: as an argument it would show in the host's
# process list. printf is a shell builtin, so it starts no process of its own. The password must not
# contain a single quote.
docker exec abofonsa-mongodb sh -c '
  printf "password: \047%s\047\n" "$MONGO_INITDB_ROOT_PASSWORD" |
    mongodump --config /dev/stdin --username "$MONGO_INITDB_ROOT_USERNAME" \
      --authenticationDatabase admin --db abofonsa --archive --quiet' \
  | gzip > "$db"

# Media lives in a Docker volume; tar it from a throwaway container that mounts it read-only.
docker run --rm \
  -v hc-abofonsa_media-data:/media:ro \
  alpine:3 tar cz -C /media . > "$media"

gzip -t "$db" "$media"
# A dump of an empty or wrong database succeeds, but is only a few hundred bytes.
if (( $(stat -c %s "$db") < 1024 )); then
  echo "backup failed: the database dump is too small to be complete" >&2
  exit 1
fi
mv "$db" "backups/abofonsa_${stamp}.archive.gz"
mv "$media" "backups/abofonsa_media_${stamp}.tar.gz"

# 14-day retention, matching the sibling app.
find backups -name '*.gz' -mtime +14 -delete

echo "backup complete:"
ls -la "backups/abofonsa_${stamp}.archive.gz" "backups/abofonsa_media_${stamp}.tar.gz"
