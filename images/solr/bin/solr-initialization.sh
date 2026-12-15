#!/bin/bash
#
# Prepares Solr for AML Screening:
#   1. Renders the database settings into the configsets
#   2. Uploads the configsets to ZooKeeper
#   3. Creates the missing collections and reloads the existing ones
#
# Safe to run more than once.
#
# Required: ZK_HOST, SOLR_URL and the variables listed in DB_VARS
# Optional: CONFIGSET_DIR, NUM_SHARDS, REPLICATION_FACTOR

set -euo pipefail

# Bash 5.2+ treats "&" in a replacement as the matched text, which would corrupt the rendered values
shopt -u patsub_replacement 2>/dev/null || true

CONFIGSET_DIR="${CONFIGSET_DIR:-/opt/solr/amlhome/configsets}"
NUM_SHARDS="${NUM_SHARDS:-1}"
REPLICATION_FACTOR="${REPLICATION_FACTOR:-1}"
RETRY_INTERVAL_SECONDS=5
WORK_DIR=""

DB_VARS=(
  AML_DB_HOSTNAME
  AML_DB_PORT
  AML_DB_NAME
  AML_DB_USERNAME
  AML_DB_PASSWORD
  SAS_DB_HOSTNAME
  SAS_DB_PORT
  SAS_DB_NAME
  SAS_DB_USERNAME
  SAS_DB_PASSWORD
)

log() {
  printf '%s\n' "$*"
}

fail() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

cleanup() {
  if [ -n "$WORK_DIR" ]; then
    rm -rf "$WORK_DIR"
  fi
}

check_environment() {
  local var missing=()
  for var in ZK_HOST SOLR_URL "${DB_VARS[@]}"; do
    if [ -z "${!var:-}" ]; then
      missing+=("$var")
    fi
  done
  if [ "${#missing[@]}" -gt 0 ]; then
    fail "Required variables are not set: ${missing[*]}"
  fi
}

xml_escape() {
  local value="$1"
  value="${value//&/&amp;}"
  value="${value//</&lt;}"
  value="${value//>/&gt;}"
  value="${value//\"/&quot;}"
  value="${value//\'/&apos;}"
  printf '%s' "$value"
}

# Works on a copy, so the configsets in the image keep their placeholders
render_configsets() {
  local file content var
  log "Rendering configsets"
  cp -r "$CONFIGSET_DIR"/. "$WORK_DIR"/
  for file in "$WORK_DIR"/*/conf/data-config.xml; do
    content="$(<"$file")"
    for var in "${DB_VARS[@]}"; do
      content="${content//"\${$var}"/$(xml_escape "${!var}")}"
    done
    printf '%s\n' "$content" > "$file"
  done
  if grep -rlE '\$\{(AML|SAS)_DB_[A-Z]+\}' "$WORK_DIR"; then
    fail "Unrendered placeholders found in the files above"
  fi
}

wait_for_zookeeper() {
  log "Waiting for ZooKeeper at $ZK_HOST"
  until solr zk ls / -z "$ZK_HOST" >/dev/null 2>&1; do
    sleep "$RETRY_INTERVAL_SECONDS"
  done
}

upload_configsets() {
  local dir name
  for dir in "$WORK_DIR"/*/; do
    name="$(basename "$dir")"
    log "Uploading configset $name"
    solr zk upconfig -n "$name" -d "${dir}conf" -z "$ZK_HOST"
  done
}

# Usage: collections_api ACTION [parameter=value ...]
collections_api() {
  local param args=(--data-urlencode "action=$1" --data-urlencode "wt=json")
  shift
  for param in "$@"; do
    args+=(--data-urlencode "$param")
  done
  curl -fsS --get "$SOLR_URL/admin/collections" "${args[@]}"
}

wait_for_solr() {
  log "Waiting for Solr at $SOLR_URL"
  until collections_api CLUSTERSTATUS >/dev/null; do
    sleep "$RETRY_INTERVAL_SECONDS"
  done
}

apply_collections() {
  local dir name existing
  existing="$(collections_api LIST)"
  for dir in "$WORK_DIR"/*/; do
    name="$(basename "$dir")"
    if grep -qF "\"$name\"" <<<"$existing"; then
      log "Reloading collection $name"
      collections_api RELOAD "name=$name" >/dev/null
    else
      log "Creating collection $name"
      collections_api CREATE \
        "name=$name" \
        "collection.configName=$name" \
        "numShards=$NUM_SHARDS" \
        "replicationFactor=$REPLICATION_FACTOR" >/dev/null
    fi
  done
}

main() {
  check_environment

  trap cleanup EXIT
  trap 'exit 143' TERM INT
  WORK_DIR="$(mktemp -d)"

  render_configsets
  wait_for_zookeeper
  upload_configsets
  wait_for_solr
  apply_collections

  log "Solr initialization completed"
}

main "$@"