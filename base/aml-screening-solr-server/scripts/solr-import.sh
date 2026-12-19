#!/bin/bash
set -uo pipefail
umask 022

COMPONENT="solr-import"
LOG_FILE=/dev/null
MAX_WAIT_SECONDS="${MAX_WAIT_SECONDS:-1800}"
POLL_INTERVAL_SECONDS="${POLL_INTERVAL_SECONDS:-5}"
PROGRESS_LOG_INTERVAL_SECONDS=60
START_TIMEOUT_SECONDS=30
MAX_REQUEST_FAILURES=12

# Collection, import type and parameters, in the order they run
IMPORTS=(
  "delta-watchlist full-import commit=true&clean=true"
  "High_Risk_Country delta-import commit=true"
  "entity_identifier delta-import commit=true"
  "Individual_entity delta-import commit=true"
  "org_entity delta-import commit=true"
  "delta-party-dim full-import commit=true&clean=true"
  "party-dim delta-import commit=true"
  "entity delta-import commit=true"
)

TOTAL=0
FAILED=()
WARNED=()
STATUS_JSON=""
RESULT=""
DETAILS=""
PREFIX=""

# Format: <time> <level> [<component>] <message>, always on one line
log() {
  local level="$1" message
  shift
  message="$(printf '%s' "$*" | tr -s '\r\n' ' ')"
  printf '%s %-5s [%s] %s\n' "$(date +%Y-%m-%dT%H:%M:%S%z)" "$level" "$COMPONENT" "$message" | tee -a "$LOG_FILE"
}

trap 'log WARN "Stop signal received, import interrupted"; exit 143' TERM INT

solr_get() {
  curl -fsS --connect-timeout 10 --max-time 60 "$SOLR_URL/$1" 2>&1
}

status_value() {
  printf '%s\n' "$STATUS_JSON" | sed -n "s/.*\"$1\" *: *\"\([^\"]*\)\".*/\1/p" | head -n 1
}

started_at() {
  printf '%s\n' "$STATUS_JSON" | grep -oiE '"(Full|Delta) Dump Started" *: *"[^"]*"'
}

# Waits until the collection has no running import and keeps the last status in STATUS_JSON
wait_until_idle() {
  local collection="$1" deadline="$2" failures=0 state begin=$SECONDS last_log=$SECONDS
  while true; do
    if STATUS_JSON="$(solr_get "$collection/dataimport?command=status&wt=json&indent=off")"; then
      failures=0
      state="$(status_value status)"
      [ "$state" = "idle" ] && return 0
      if [ "$state" != "busy" ]; then
        RESULT="FAILED"
        DETAILS="Unexpected import status: ${state:-none}"
        return 1
      fi
    else
      failures=$((failures + 1))
      log WARN "$PREFIX status request failed ($failures/$MAX_REQUEST_FAILURES): $STATUS_JSON"
      if [ "$failures" -ge "$MAX_REQUEST_FAILURES" ]; then
        RESULT="FAILED"
        DETAILS="Status request failed: $STATUS_JSON"
        STATUS_JSON=""
        return 1
      fi
    fi
    if [ "$SECONDS" -ge "$deadline" ]; then
      RESULT="TIMEOUT"
      DETAILS="Import still running after $MAX_WAIT_SECONDS seconds"
      return 1
    fi
    if [ $((SECONDS - last_log)) -ge "$PROGRESS_LOG_INTERVAL_SECONDS" ]; then
      log INFO "$PREFIX still waiting for the import to finish ($((SECONDS - begin))s)"
      last_log=$SECONDS
    fi
    sleep "$POLL_INTERVAL_SECONDS"
  done
}

execute_import() {
  local collection="$1" type="$2" params="$3"
  local deadline=$((SECONDS + MAX_WAIT_SECONDS)) previous response start_deadline

  wait_until_idle "$collection" "$deadline" || return
  previous="$(started_at)"
  STATUS_JSON=""

  if ! response="$(solr_get "$collection/dataimport?command=$type&$params&wt=json&indent=off")"; then
    RESULT="FAILED"
    DETAILS="Import request failed: $response"
    return
  fi

  # An idle status belongs to this import only after the recorded start time changes
  start_deadline=$((SECONDS + START_TIMEOUT_SECONDS))
  while true; do
    wait_until_idle "$collection" "$deadline" || return
    [ -n "$(started_at)" ] && [ "$(started_at)" != "$previous" ] && break
    if [ "$SECONDS" -ge "$start_deadline" ]; then
      STATUS_JSON=""
      RESULT="FAILED"
      DETAILS="Solr has no record of this import, it did not start or Solr restarted"
      return
    fi
    sleep 1
  done

  if printf '%s\n' "$STATUS_JSON" | grep -iE 'failed|rolled ?back|aborted' >/dev/null; then
    RESULT="FAILED"
    DETAILS="Solr reported a failed import, check the Solr server log"
  elif [ "$(status_value 'Total Requests made to DataSource')" = "0" ]; then
    RESULT="NO_QUERY"
    DETAILS="Solr did not query the database, check that data-config.xml supports $type"
  else
    RESULT="SUCCESS"
    DETAILS="$(status_value '')"
    DETAILS="${DETAILS:-No changes found}"
  fi
}

run_import() {
  local collection="$1" type="$2" params="$3" begin=$SECONDS level rows docs skipped
  RESULT=""
  DETAILS=""
  STATUS_JSON=""
  TOTAL=$((TOTAL + 1))
  PREFIX="[$TOTAL/${#IMPORTS[@]}] $collection:"

  log INFO "$PREFIX $type started"

  execute_import "$collection" "$type" "$params"
  rows="$(status_value 'Total Rows Fetched')"
  docs="$(status_value 'Total Documents Processed')"
  skipped="$(status_value 'Total Documents Skipped')"

  case "$RESULT" in
    SUCCESS) level=INFO ;;
    NO_QUERY) level=WARN; WARNED+=("$collection") ;;
    *) level=ERROR; FAILED+=("$collection") ;;
  esac

  log "$level" "$PREFIX $RESULT in $((SECONDS - begin))s, rows fetched: ${rows:-N/A}, documents processed: ${docs:-N/A}, skipped: ${skipped:-N/A}"
  log "$level" "$PREFIX $DETAILS"
}

for var in SOLR_URL LOG_DIR; do
  if [ -z "${!var:-}" ]; then
    log ERROR "Required variable is not set: $var"
    exit 1
  fi
done

file="$LOG_DIR/solr-import-$(date +%Y-%m-%d).log"
if error="$({ mkdir -p "$LOG_DIR" && : >> "$file"; } 2>&1)"; then
  LOG_FILE="$file"
  log INFO "Log file: $LOG_FILE"
else
  log WARN "Cannot write the log file $file, logging to the pod output only. Reason: $error"
fi

log INFO "Solr import started: ${#IMPORTS[@]} collections, Solr at $SOLR_URL"

for import in "${IMPORTS[@]}"; do
  read -r collection type params <<<"$import"
  run_import "$collection" "$type" "$params"
done

log INFO "Summary: $TOTAL collections, $((TOTAL - ${#FAILED[@]} - ${#WARNED[@]})) succeeded, ${#WARNED[@]} with warnings, ${#FAILED[@]} failed"
[ "${#WARNED[@]}" -eq 0 ] || log WARN "Collections with warnings: ${WARNED[*]}"

if [ "${#FAILED[@]}" -gt 0 ]; then
  log ERROR "Failed collections: ${FAILED[*]}"
  log ERROR "Solr import failed after ${SECONDS}s"
  exit 1
fi
log INFO "Solr import completed in ${SECONDS}s"