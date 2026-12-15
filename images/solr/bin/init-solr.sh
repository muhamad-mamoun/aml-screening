#!/bin/bash
set -euo pipefail
shopt -u patsub_replacement 2>/dev/null || true

: "${ZK_HOST:?ZK_HOST is not set}"
: "${SOLR_URL:?SOLR_URL is not set}"
CONFIGSET_DIR="${CONFIGSET_DIR:-/opt/solr/amlhome/configsets}"
REPLICATION_FACTOR="${REPLICATION_FACTOR:-1}"
NUM_SHARDS="${NUM_SHARDS:-1}"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

VARS=(AML_DB_HOSTNAME AML_DB_PORT AML_DB_NAME AML_DB_USERNAME AML_DB_PASSWORD SAS_DB_HOSTNAME SAS_DB_PORT SAS_DB_NAME SAS_DB_USERNAME SAS_DB_PASSWORD)
for v in "${VARS[@]}"; do
  : "${!v:?$v is not set}"
done

xml_escape() {
  local s="$1"
  s="${s//&/&amp;}"
  s="${s//</&lt;}"
  s="${s//>/&gt;}"
  s="${s//\"/&quot;}"
  s="${s//\'/&apos;}"
  printf "%s" "$s"
}

echo "Rendering configsets"
cp -r "$CONFIGSET_DIR"/. "$WORK_DIR"/
for f in "$WORK_DIR"/*/conf/data-config.xml; do
  content="$(<"$f")"
  for v in "${VARS[@]}"; do
    content="${content//"\${$v}"/$(xml_escape "${!v}")}"
  done
  printf "%s\n" "$content" > "$f"
done
if grep -rlE "\\$\{(AML|SAS)_DB_[A-Z]+\}" "$WORK_DIR"; then
  echo "Unrendered placeholders found"
  exit 1
fi

echo "Waiting for ZooKeeper at $ZK_HOST"
until solr zk ls / -z "$ZK_HOST" >/dev/null 2>&1; do
  sleep 5
done

for dir in "$WORK_DIR"/*/; do
  name="$(basename "$dir")"
  echo "Uploading configset $name"
  solr zk upconfig -n "$name" -d "$dir/conf" -z "$ZK_HOST"
done

echo "Waiting for Solr at $SOLR_URL"
until curl -fsS -o /dev/null "$SOLR_URL/admin/collections?action=CLUSTERSTATUS&wt=json"; do
  sleep 5
done

collections="$(curl -fsS "$SOLR_URL/admin/collections?action=LIST&wt=json")"
for dir in "$WORK_DIR"/*/; do
  name="$(basename "$dir")"
  if grep -q "\"$name\"" <<<"$collections"; then
    echo "Reloading collection $name"
    curl -fsS -o /dev/null --get "$SOLR_URL/admin/collections" \
      --data-urlencode "action=RELOAD" \
      --data-urlencode "name=$name"
  else
    echo "Creating collection $name"
    curl -fsS -o /dev/null --get "$SOLR_URL/admin/collections" \
      --data-urlencode "action=CREATE" \
      --data-urlencode "name=$name" \
      --data-urlencode "collection.configName=$name" \
      --data-urlencode "numShards=$NUM_SHARDS" \
      --data-urlencode "replicationFactor=$REPLICATION_FACTOR"
  fi
done

echo "Solr initialization completed"