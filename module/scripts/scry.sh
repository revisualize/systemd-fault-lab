#!/usr/bin/env bash
#
# scry.sh: the verifier. Checks that a recovery is complete, not just that
# the service came back.
#
# Revision: 12
# Updated:  2026-12
# Passes only when all of these hold at every one of its checks:
#   1. configuration and both unit files match the baseline (checksums,
#      the configuration file's mode), and neither unit has a drop-in
#      directory, persistent or runtime
#   2. the definitions systemd has loaded are the lab's own: each unit is
#      loaded from the lab's unit file, with no drop-in and no edit waiting
#      for a reload, and the user manager's environment sets no APPRENTICE_
#      variable
#   3. both units are active and running, and listen on 127.0.0.1 only,
#      each port held by the main process of the unit that owns it, and
#      nothing listens on TCP port 8779, the port only fault F5 uses
#   4. the health check answers "200 apprentice-ok", and curl reports the
#      transfer complete
#   5. neither unit's main process changed and neither restart counter
#      moved from the values read just before the first check, so it stayed
#      up rather than came back up
# The checks are samples, five of them 15 seconds apart by default. A change
# that comes and goes between two checks is not seen.
# A query that fails is not an answer: a systemd or ss query that fails or
# leaves out the property asked for, a curl that fails on this host rather
# than at the service, a fault record that is not the file fault.sh writes,
# or a baseline with a value missing ends the run as CANNOT CHECK, never as
# a pass. A health request the service refuses, times out, or cuts short is
# an answer about the service, and fails the check.
# With a fault active, a pass removes the active fault, then appends the
# clearance to state/fault_history.log, and says CLEAR only when both of
# those worked; if the append fails, it puts the fault back on record, and
# says so if it cannot. The record is compared before and after the window,
# not in between: a record that differs at the end was not the one
# watched. With no
# fault active, a pass says CLEAR and records nothing. On a failure the
# fault stays active.
# Before the first check it makes up to 10 attempts, a second apart, to see
# both ports listening. Both units are Type=simple: a start request can
# return once the process is forked, before the program binds its port, so
# a scry run right after a start can otherwise find nothing listening on a
# recovery that is complete. The attempt count is fixed, not a setting; the
# time the attempts take depends on how fast ss answers.
# SCRY_CHECKS (1 to 9999) and SCRY_INTERVAL (0 to 9999 seconds) change the
# window; the defaults are 5 and 15, and the first line and the CLEAR line
# name the window used. Exit 0 pass; 1 fail; 2 cannot check.

set -u;

# shellcheck source=library.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/library.sh";

checks="${SCRY_CHECKS:-5}";
interval="${SCRY_INTERVAL:-15}";
# Each value on its own, as one line of digits with no leading zero, so a
# value with a newline or one too large for the shell to compare is refused
# rather than misread.
if ! [[ "${checks}" =~ ^[1-9][0-9]{0,3}$ ]] || ! [[ "${interval}" =~ ^(0|[1-9][0-9]{0,3})$ ]]; then
  say "SCRY_CHECKS must be a whole number from 1 to 9999 and SCRY_INTERVAL one from 0 to 9999, each written without leading zeros";
  exit 2;
fi;

require_not_root || exit 2;
require_commands systemctl curl sha256sum stat ss awk sed grep cut tr head date wc cmp || exit 2;
require_user_manager || exit 2;

# The fault on record, read before anything is watched: a record that
# cannot be read is not "no fault".
if ! read_fault_record; then
  say "CANNOT CHECK ${fault_problem}";
  exit 2;
fi;

say "scrying: $(date +%Y-%m-%dT%H:%M:%S%:z), ${checks} check(s) ${interval} s apart";
failed=0;

# Up to 10 attempts, a second apart, for both ports to listen. A port that
# still does not listen is reported by the listener check below.
ready_attempt=0;
ready_status=1;
for ready_attempt in 1 2 3 4 5 6 7 8 9 10; do
  ready_output="$(listener_findings)";
  ready_status=$?;
  if [ "${ready_status}" -ne 1 ]; then
    break;
  fi;
  sleep 1;
done;
if [ "${ready_status}" -eq 0 ]; then
  say "ok   listeners ready after ${ready_attempt} check(s)";
elif [ "${ready_status}" -ne 1 ]; then
  # A listener query that failed is not a slow start: stop here.
  say "CANNOT CHECK ${ready_output:-listeners: the listener check failed (status ${ready_status})}";
  exit 2;
fi;

report_findings() {
  # report_findings PREFIX OUTPUT STATUS: print the finder's lines. Status 0
  # with no lines is a pass; status 2, or any status other than 0 and 1,
  # cannot check and ends the run; status 1, or any line printed, fails.
  # A finder that returns 1 without saying why still fails.
  local prefix="${1}";
  local output="${2}";
  local status="${3}";
  if [ "${status}" -ne 0 ] && [ "${status}" -ne 1 ]; then
    if [ -z "${output}" ]; then
      output="a check ended with status ${status} and printed nothing";
    fi;
    while IFS= read -r line; do say "CANNOT CHECK ${prefix}${line}"; done <<< "${output}";
    exit 2;
  fi;
  if [ "${status}" -ne 0 ] && [ -z "${output}" ]; then
    output="a check failed without printing why";
  fi;
  if [ -n "${output}" ]; then
    while IFS= read -r line; do say "FAIL ${prefix}${line}"; done <<< "${output}";
    return 1;
  fi;
  return 0;
}

for finder in baseline_findings definition_findings unit_findings listener_findings; do
  findings="$("${finder}")";
  finder_status=$?;
  if report_findings "" "${findings}" "${finder_status}"; then
    case "${finder}" in
      baseline_findings) say "ok   files match the baseline";;
      definition_findings) say "ok   systemd runs the lab's own definitions";;
      unit_findings) say "ok   both units active and running";;
      listener_findings) say "ok   ports listen on 127.0.0.1 only";;
    esac;
  else
    failed=1;
  fi;
done;

if [ "${failed}" -ne 0 ]; then
  say "NOT CLEAR: fix the findings above before watching the window";
  exit 1;
fi;

# The window. Record each unit's main process and restart counter once,
# then require every check to see the same values. A value that cannot be
# read is not a value to compare.
if ! start_apprentice="$(unit_identity "${apprentice_unit}")" || ! start_wellspring="$(unit_identity "${wellspring_unit}")"; then
  say "CANNOT CHECK could not read each unit's main process and restart counter (apprentice '${start_apprentice:-}', wellspring '${start_wellspring:-}')";
  exit 2;
fi;
# A unit with no main process before the window has not held up; the
# state check above saw it running, so it stopped or restarted since.
if [ "${start_apprentice%%/*}" = "0" ] || [ "${start_wellspring%%/*}" = "0" ]; then
  say "FAIL a unit has no main process as the window starts (apprentice ${start_apprentice}, wellspring ${start_wellspring})";
  say "NOT CLEAR: the lab did not hold at every check";
  exit 1;
fi;
check_number=1;
completed=0;
while [ "${check_number}" -le "${checks}" ]; do
  if [ "${check_number}" -gt 1 ]; then
    sleep "${interval}";
  fi;
  reply="$(health_reply)";
  health_status=$?;
  if ! now_apprentice="$(unit_identity "${apprentice_unit}")" || ! now_wellspring="$(unit_identity "${wellspring_unit}")"; then
    say "CANNOT CHECK check ${check_number}: could not read each unit's main process and restart counter";
    exit 2;
  fi;
  check_failed=0;
  if [ "${health_status}" -ne 0 ] && ! curl_reached_service "${health_status}"; then
    say "CANNOT CHECK check ${check_number}: curl failed on this host (exit ${health_status}), so the health check did not run";
    exit 2;
  elif [ "${health_status}" -ne 0 ]; then
    say "FAIL check ${check_number}: the health request failed (curl exit ${health_status}) after receiving ${reply}";
    check_failed=1;
  elif [ "${reply}" != "200 ${health_body}" ]; then
    say "FAIL check ${check_number}: health answered ${reply}";
    check_failed=1;
  fi;
  if [ "${now_apprentice}" != "${start_apprentice}" ] || [ "${now_wellspring}" != "${start_wellspring}" ]; then
    say "FAIL check ${check_number}: a unit stopped or restarted (process ID and restart count apprentice ${start_apprentice} to ${now_apprentice}, wellspring ${start_wellspring} to ${now_wellspring})";
    check_failed=1;
  fi;
  # Recheck the files, the loaded definitions, the unit states, and the
  # listeners at every check: a running service keeps answering after its
  # configuration file changes.
  for finder in baseline_findings definition_findings unit_findings listener_findings; do
    findings="$("${finder}")";
    finder_status=$?;
    if ! report_findings "check ${check_number}: " "${findings}" "${finder_status}"; then
      check_failed=1;
    fi;
  done;
  if [ "${check_failed}" -ne 0 ]; then
    failed=1;
  else
    say "ok   check ${check_number} of ${checks}: ${reply}, files, definitions, units, and listeners unchanged";
  fi;
  completed=$((completed + 1));
  check_number=$((check_number + 1));
done;

if [ "${failed}" -ne 0 ]; then
  say "NOT CLEAR: the lab did not hold at every check";
  exit 1;
fi;
# A run that checked nothing has verified nothing.
if [ "${completed}" -ne "${checks}" ]; then
  say "CANNOT CHECK ${completed} of ${checks} check(s) ran";
  exit 2;
fi;

window="${completed} check(s) ${interval} s apart";
# The record must be the one read before the window: a fault injected or
# changed while the window ran was not the one watched. Compared before and
# after the window only: a change undone before the end is not seen.
saved_record="${fault_record}";
if ! read_fault_record; then
  say "CANNOT CHECK the lab held for ${window}, but ${fault_problem}";
  exit 2;
fi;
if [ "${fault_record}" != "${saved_record}" ]; then
  say "CANNOT CHECK the lab held for ${window}, but ${active_fault_file} differs from the one read before the window";
  exit 2;
fi;
if [ -z "${fault_id}" ]; then
  say "CLEAR: no fault was active, and the lab held for ${window}";
  exit 0;
fi;
# Remove the record first, then append the clearance, so the history never
# says a fault was cleared while it is still on record. If the append
# fails, the record goes back.
if ! rm -f -- "${active_fault_file}" || [ -e "${active_fault_file}" ]; then
  say "CANNOT CHECK the lab held for ${window}, but ${active_fault_file} could not be removed; ${fault_id} is still on record and no clearance was recorded";
  exit 2;
fi;
if ! mkdir -p -- "${state_directory}" || ! echo "$(date -u +%Y-%m-%dT%H:%M:%SZ) cleared ${fault_id} (injected ${fault_injected}) after ${window}" >> "${state_directory}/fault_history.log"; then
  if printf '%s\n' "${fault_record}" > "${active_fault_file}"; then
    say "CANNOT CHECK the lab held for ${window}, but the clearance could not be written to state/fault_history.log; ${fault_id} is back on record";
  else
    say "CANNOT CHECK the lab held for ${window}, but the clearance could not be written to state/fault_history.log, and ${fault_id} could not be put back on record";
  fi;
  exit 2;
fi;
say "CLEAR: ${fault_id} recovered and verified over ${window}; recorded in state/fault_history.log";
exit 0;
