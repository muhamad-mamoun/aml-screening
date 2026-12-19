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
WAIT_LOG_INTERVAL_SECONDS=30
COMPONENT="solr-initialization"
WORK_DIR=""
CREATED=0
RELOADED=0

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

# Format: <time> <level> [<component>] <message>
log() {
  local level="$1"
  shift
  printf '%s %-5s [%s] %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$level" "$COMPONENT" "$*"
}

fail() {
  log ERROR "$*"
  exit 1
}

# Logs each line of a command output
log_output() {
  local level="$1" line
  while IFS= read -r line; do
    [ -z "$line" ] || log "$level" "  $line"
  done <<<"$2"
}

finish() {
  local code=$?
  if [ -n "$WORK_DIR" ]; then
    rm -rf "$WORK_DIR"
  fi
  if [ "$code" -ne 0 ]; then
    log ERROR "Solr initialization failed after ${SECONDS}s (exit code $code)"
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
  local file content var unrendered
  log INFO "Step 1/5: Adding the database settings to the configsets"
  log INFO "  AML database: $AML_DB_HOSTNAME:$AML_DB_PORT/$AML_DB_NAME"
  log INFO "  SAS database: $SAS_DB_HOSTNAME:$SAS_DB_PORT/$SAS_DB_NAME"
  cp -r "$CONFIGSET_DIR"/. "$WORK_DIR"/
  for file in "$WORK_DIR"/*/conf/data-config.xml; do
    content="$(<"$file")"
    for var in "${DB_VARS[@]}"; do
      content="${content//"\${$var}"/$(xml_escape "${!var}")}"
    done
    printf '%s\n' "$content" > "$file"
  done
  if unrendered="$(cd "$WORK_DIR" && grep -rlE '\$\{(AML|SAS)_DB_[A-Z]+\}' .)"; then
    log ERROR "These files still contain database placeholders:"
    log_output ERROR "$unrendered"
    fail "Could not add the database settings to the configsets"
  fi
}

# Usage: wait_for NAME COMMAND [argument ...]
wait_for() {
  local name="$1" begin=$SECONDS last_log=$SECONDS output
  shift
  until output="$("$@" 2>&1)"; do
    if [ $((SECONDS - last_log)) -ge "$WAIT_LOG_INTERVAL_SECONDS" ]; then
      log WARN "  $name is not ready after $((SECONDS - begin))s, still waiting. Last error:"
      log_output WARN "$(tail -n 1 <<<"$output")"
      last_log=$SECONDS
    fi
    sleep "$RETRY_INTERVAL_SECONDS"
  done
  log INFO "  $name is ready"
}

wait_for_zookeeper() {
  log INFO "Step 2/5: Waiting for ZooKeeper at $ZK_HOST"
  wait_for ZooKeeper solr zk ls / -z "$ZK_HOST"
}

upload_configsets() {
  local dir name output
  log INFO "Step 3/5: Uploading the configsets to ZooKeeper"
  for dir in "$WORK_DIR"/*/; do
    name="$(basename "$dir")"
    if ! output="$(solr zk upconfig -n "$name" -d "${dir}conf" -z "$ZK_HOST" 2>&1)"; then
      log_output ERROR "$output"
      fail "Could not upload the configset $name"
    fi
    log INFO "  Uploaded: $name"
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
  log INFO "Step 4/5: Waiting for Solr at $SOLR_URL"
  wait_for Solr collections_api CLUSTERSTATUS
}

# Usage: change_collection ACTION NAME [parameter=value ...]
change_collection() {
  local action="$1" name="$2" output
  shift 2
  if ! output="$(collections_api "$action" "name=$name" "$@" 2>&1)"; then
    log_output ERROR "$output"
    fail "Could not $action the collection $name, check the Solr server log"
  fi
}

apply_collections() {
  local dir name existing
  log INFO "Step 5/5: Creating or reloading the collections"
  if ! existing="$(collections_api LIST 2>&1)"; then
    log_output ERROR "$existing"
    fail "Could not list the Solr collections, check the Solr server log"
  fi
  for dir in "$WORK_DIR"/*/; do
    name="$(basename "$dir")"
    if grep -qF "\"$name\"" <<<"$existing"; then
      change_collection RELOAD "$name"
      log INFO "  Reloaded: $name"
      RELOADED=$((RELOADED + 1))
    else
      change_collection CREATE "$name" \
        "collection.configName=$name" \
        "numShards=$NUM_SHARDS" \
        "replicationFactor=$REPLICATION_FACTOR"
      log INFO "  Created: $name"
      CREATED=$((CREATED + 1))
    fi
  done
}

main() {
  trap finish EXIT
  trap 'log WARN "Stop signal received"; exit 143' TERM INT

  log INFO "Solr initialization started"
  check_environment
  WORK_DIR="$(mktemp -d)"

  render_configsets
  wait_for_zookeeper
  upload_configsets
  wait_for_solr
  apply_collections

  log INFO "Solr initialization completed in ${SECONDS}s: $CREATED collections created, $RELOADED reloaded"
}

main "$@"