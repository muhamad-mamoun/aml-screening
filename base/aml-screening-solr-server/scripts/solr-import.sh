#!/bin/bash
set -uo pipefail
umask 022
trap 'echo "Interrupted"; exit 143' TERM INT

: "${SOLR_URL:?SOLR_URL is not set}"
: "${LOG_DIR:?LOG_DIR is not set}"
MAX_WAIT_SECONDS="${MAX_WAIT_SECONDS:-1800}"
POLL_INTERVAL_SECONDS="${POLL_INTERVAL_SECONDS:-5}"
START_TIMEOUT_SECONDS=30
MAX_REQUEST_FAILURES=12

TOTAL=0
FAILED=()
WARNED=()
STATUS_JSON=""
RESULT=""
DETAILS=""

LOG_FILE="$LOG_DIR/solr-import-$(date +%Y-%m-%d).log"
if ! { mkdir -p "$LOG_DIR" && : >> "$LOG_FILE"; }; then
  echo "WARNING: cannot write to $LOG_FILE, logging to the pod output only"
  LOG_FILE=/dev/null
fi

log() {
  printf '%s\n' "$*" | tee -a "$LOG_FILE"
}

now() {
  date '+%Y-%m-%d %H:%M:%S %z'
}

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
  local collection="$1" deadline="$2" failures=0 state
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
  local collection="$1" type="$2" params="$3" begin=$SECONDS rows docs skipped
  RESULT=""
  DETAILS=""
  STATUS_JSON=""
  TOTAL=$((TOTAL + 1))

  log ""
  log "Collection     : $collection"
  log "Import Type    : $type"
  log "Start Time     : $(now)"

  execute_import "$collection" "$type" "$params"
  rows="$(status_value 'Total Rows Fetched')"
  docs="$(status_value 'Total Documents Processed')"
  skipped="$(status_value 'Total Documents Skipped')"

  log "End Time       : $(now)"
  log "Status         : $RESULT"
  log "Details        : $DETAILS"
  log "Rows Fetched   : ${rows:-N/A}"
  log "Docs Processed : ${docs:-N/A}"
  log "Docs Skipped   : ${skipped:-N/A}"
  log "Duration       : $((SECONDS - begin)) sec"
  log "----------------------------------------------------"

  case "$RESULT" in
    SUCCESS) ;;
    NO_QUERY) WARNED+=("$collection") ;;
    *) FAILED+=("$collection") ;;
  esac
}

log "===================================================="
log "SOLR IMPORT REPORT"
log "Execution Date : $(now)"
log "===================================================="

run_import delta-watchlist full-import "commit=true&clean=true"
run_import High_Risk_Country delta-import "commit=true"
run_import entity_identifier delta-import "commit=true"
run_import Individual_entity delta-import "commit=true"
run_import org_entity delta-import "commit=true"
run_import delta-party-dim full-import "commit=true&clean=true"
run_import party-dim delta-import "commit=true"
run_import entity delta-import "commit=true"

log "===================================================="
log "IMPORT FINISHED: $(now)"
log "Succeeded      : $((TOTAL - ${#FAILED[@]} - ${#WARNED[@]})) of $TOTAL"
log "Warnings       : ${WARNED[*]:-none}"
log "Failed         : ${FAILED[*]:-none}"
log "===================================================="

[ "${#FAILED[@]}" -eq 0 ]