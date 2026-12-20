#!/usr/bin/env bash
#
# teardown.sh: undo setup.sh and any fault left in place.
# Revision: 8
# Updated:  2026-12
#
# lab.sh teardown runs this first, from the module directory, and stops if
# it fails. Safe to run twice and after a setup that stopped halfway. Every
# step checks before it acts, and it stops instead of reporting success
# whenever it cannot check.
#
# Files inside the module directory (configuration, state/, evidence/) go when lab.sh
# archives and removes the module; this script leaves them for that archive.

set -u;

# shellcheck source=library.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/library.sh";

require_not_root || exit 1;
require_commands systemctl || exit 1;

# 1. Refuse to report success without being able to check.
if ! command -v ss >/dev/null 2>&1; then
  say "STOP: ss is missing, so the ports cannot be checked afterwards (install iproute2)";
  exit 1;
fi;
require_user_manager || exit 1;

# 2. Evidence first. Every fault leaves a unit failed, and reset-failed in
# step 5 erases that state, so capture it while it still exists. Best
# effort: a failed capture is reported and teardown carries on.
known_units=0;
for unit in "${apprentice_unit}" "${wellspring_unit}"; do
  if [ "$(unit_property "${unit}" LoadState)" != "not-found" ]; then
    known_units=$((known_units + 1));
  fi;
done;
if [ "${known_units}" -gt 0 ]; then
  bash "${module_directory}/scripts/evidence.sh" teardown || say "evidence capture failed; continuing";
fi;

# 3. Stop both units if the manager knows them, but only when the manager
# loaded the unit from this lab's own unit file and that file is still there
# and carries the lab's marker: a running or failed unit of the same name
# from anywhere else is the user's, and is left and reported. A running unit
# whose file is gone is left too, because nothing shows this lab wrote it;
# so is a failed one, whose record stays for you to read. An inactive unit
# whose file is gone, or that was loaded from anywhere else, has nothing to
# stop and is named and skipped, so a unit you stopped after a report does
# not keep teardown failing. Stopping a stopped unit is fine; a stop that
# fails is not.
problems=0;
lab_units="";
for unit in "${apprentice_unit}" "${wellspring_unit}"; do
  if [ "$(unit_property "${unit}" LoadState)" = "not-found" ]; then
    continue;
  fi;
  if [ "${unit}" = "${apprentice_unit}" ]; then
    lab_file="${apprentice_unit_file}";
  else
    lab_file="${wellspring_unit_file}";
  fi;
  fragment="$(unit_property "${unit}" FragmentPath)";
  if [ "${fragment}" != "${lab_file}" ]; then
    if [ "$(unit_property "${unit}" ActiveState)" = "inactive" ]; then
      say "left ${unit}: it is loaded from ${fragment:-a file the manager did not name}, not from this lab's unit file, and is not running";
      continue;
    fi;
    say "STOP: ${unit} is loaded from ${fragment:-a file the manager did not name}, not from this lab's unit file; not stopped. If it is yours, stop it yourself: systemctl --user stop ${unit}";
    problems=$((problems + 1));
    continue;
  fi;
  if [ ! -e "${lab_file}" ] && [ ! -L "${lab_file}" ] && [ "$(unit_property "${unit}" ActiveState)" = "inactive" ]; then
    say "left ${unit}: its unit file ${lab_file} is gone and the unit is not running";
    continue;
  fi;
  if ! carries_marker "${lab_file}"; then
    say "STOP: ${unit} is loaded from ${lab_file}, which is gone or does not carry this lab's marker; not stopped. If it is yours, stop it yourself: systemctl --user stop ${unit}";
    problems=$((problems + 1));
    continue;
  fi;
  systemctl --user stop "${unit}" || { say "STOP: could not stop ${unit}"; exit 1; };
  say "stopped ${unit}";
  lab_units="${lab_units} ${unit}";
done;

# 4. Remove the unit files and the F5 drop-in, but only files carrying the
# lab's marker. Anything else with the same name is left and reported.
for path in "${apprentice_unit_file}" "${wellspring_unit_file}" "${apprentice_dropin_file}"; do
  if [ ! -e "${path}" ]; then
    continue;
  fi;
  if ! carries_marker "${path}"; then
    say "STOP: ${path} was not written by this lab; left in place";
    problems=$((problems + 1));
    continue;
  fi;
  rm -f -- "${path}" || { say "STOP: could not remove ${path}"; exit 1; };
  say "removed ${path}";
done;
if [ -d "${apprentice_dropin_directory}" ]; then
  if rmdir -- "${apprentice_dropin_directory}"; then
    say "removed ${apprentice_dropin_directory}";
  else
    say "STOP: ${apprentice_dropin_directory} holds files this lab did not write; left in place";
    problems=$((problems + 1));
  fi;
fi;

# 4b. Remove the directories setup.sh created outside this module, deepest
# first, and only while empty: rmdir refuses a directory that holds anything,
# so one with files this lab did not write is left in place and reported.
if [ -f "${created_directories_file}" ]; then
  remaining_directories="";
  while IFS= read -r directory; do
    { [ -n "${directory}" ] && [ -e "${directory}" ]; } || continue;
    if rmdir -- "${directory}" 2>/dev/null; then
      say "removed ${directory}";
    else
      say "left ${directory} in place: it holds files this lab did not write";
      remaining_directories="${directory}
${remaining_directories}";
    fi;
  done < <(tac -- "${created_directories_file}");
  if ! printf '%s' "${remaining_directories}" > "${created_directories_file}"; then
    say "STOP: could not update ${created_directories_file}";
    exit 1;
  fi;
fi;

# 5. Reload, then clear the failed state the faults left (captured in step
# 2), on the lab's own units only. reset-failed runs only on a unit that is
# failed, and is checked.
systemctl --user daemon-reload || { say "STOP: daemon-reload failed"; exit 1; };
for unit in "${apprentice_unit}" "${wellspring_unit}"; do
  case " ${lab_units} " in
    *" ${unit} "*) ;;
    *) continue ;;
  esac;
  if [ "$(unit_property "${unit}" ActiveState)" = "failed" ]; then
    systemctl --user reset-failed "${unit}" || { say "STOP: could not clear the failed state of ${unit}"; exit 1; };
    say "cleared the failed state of ${unit}";
  fi;
done;

# 6. Check, do not assume.
for unit in "${apprentice_unit}" "${wellspring_unit}"; do
  load_state="$(unit_property "${unit}" LoadState)";
  if [ "${load_state}" != "not-found" ]; then
    say "STOP: ${unit} is still known to the manager (LoadState=${load_state})";
    problems=$((problems + 1));
  fi;
  if [ "$(unit_property "${unit}" ActiveState)" = "failed" ]; then
    say "STOP: ${unit} is still failed";
    problems=$((problems + 1));
  fi;
done;
for port in "${apprentice_port}" "${wellspring_port}"; do
  if ! listeners="$(listen_lines "${port}")"; then
    say "STOP: ss failed, so port ${port} cannot be checked";
    exit 1;
  fi;
  if [ -n "${listeners}" ]; then
    say "STOP: port ${port} still has a listener: ${listeners}";
    problems=$((problems + 1));
  fi;
done;
if [ "${problems}" -ne 0 ]; then
  exit 1;
fi;

say "torn down: units gone, ports ${apprentice_port} and ${wellspring_port} free";
exit 0;
