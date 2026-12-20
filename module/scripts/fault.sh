#!/usr/bin/env bash
#
# fault.sh: inject one fault at a time into the apprentice, or reset.
# Revision: 13
# Updated:  2026-12
#
# Usage:
#   bash scripts/fault.sh list
#   bash scripts/fault.sh status [--reveal]
#   bash scripts/fault.sh inject F1|F2|F3|F4|F5
#   bash scripts/fault.sh inject --blind
#   bash scripts/fault.sh reset
#
# inject refuses unless check.sh passes, so a fault is only ever added to a
# healthy lab, and only one is ever active. --blind picks one at random and
# does not say which: diagnose it from evidence.
#
# reset is the instructor's way back. It captures an evidence bundle first,
# restores every file from the baseline, starts each unit once, and then
# runs scry.sh, which clears the fault only when the lab passes. A learner
# should recover by hand from the procedure instead, then run scry.sh.
#
# Exit 0 done; 1 refused or failed; 2 usage error or cannot check.

set -u;

# shellcheck source=library.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/library.sh";

fault_ids="F1 F2 F3 F4 F5";
missing_executable="${module_directory}/programs/apprentice";

usage() {
  echo "Usage:";
  echo "  bash scripts/fault.sh list";
  echo "  bash scripts/fault.sh status [--reveal]";
  echo "  bash scripts/fault.sh inject F1|F2|F3|F4|F5";
  echo "  bash scripts/fault.sh inject --blind";
  echo "  bash scripts/fault.sh reset";
}

list_faults() {
  # What each fault changes, without its symptom or its diagnosis.
  echo "F1  changes one value in configuration/apprentice.environment, then restarts the apprentice";
  echo "F2  changes the mode of configuration/apprentice.environment, then restarts the apprentice";
  echo "F3  changes the apprentice's unit file, reloads, then restarts it";
  echo "F4  stops one unit";
  echo "F5  adds a drop-in to the apprentice's unit, reloads, then restarts it";
}

record_fault() {
  # record_fault ID BLIND: written before the change, so a partial
  # injection is still on record.
  mkdir -p -- "${state_directory}" || return 1;
  {
    echo "${1}";
    echo "injected_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)";
    echo "blind=${2}";
  } > "${active_fault_file}";
}

inject() {
  # For F1, F2, and F3 the restart's own status is ignored on purpose: the
  # restart is meant to fail (that failure is the fault), and the fault is
  # already on record either way. F4 stops a unit and F5 restarts the
  # apprentice on another port; both should succeed, so their status is
  # checked, and a failure reports the injection as failed partway.
  local fault_id="${1}";
  case "${fault_id}" in
    F1)
      sed -i 's/^APPRENTICE_MODE=.*/APPRENTICE_MODE=invalid/' -- "${configuration_file}" || return 1;
      systemctl --user restart "${apprentice_unit}" >/dev/null 2>&1;
      ;;
    F2)
      chmod 200 -- "${configuration_file}" || return 1;
      systemctl --user restart "${apprentice_unit}" >/dev/null 2>&1;
      ;;
    F3)
      sed -i "s|^ExecStart=.*|ExecStart=${missing_executable} --configuration ${configuration_file}|" -- "${apprentice_unit_file}" || return 1;
      systemctl --user daemon-reload || return 1;
      systemctl --user restart "${apprentice_unit}" >/dev/null 2>&1;
      ;;
    F4)
      systemctl --user stop "${wellspring_unit}" || return 1;
      ;;
    F5)
      mkdir -p -- "${apprentice_dropin_directory}" || return 1;
      printf '%s\n[Service]\nEnvironment=APPRENTICE_PORT=%s\n' "${unit_marker}" "${fault_port}" > "${apprentice_dropin_file}" || return 1;
      systemctl --user daemon-reload || return 1;
      systemctl --user restart "${apprentice_unit}" || return 1;
      ;;
    *)
      return 2;
      ;;
  esac;
  return 0;
}

reset_lab() {
  if [ ! -f "${baseline_directory}/baseline.txt" ]; then
    say "no baseline; run setup.sh first";
    return 1;
  fi;
  # Check the configuration and every unit and drop-in path reset writes
  # before writing anything, evidence included, so a refusal changes
  # nothing. (A FIFO among the drop-ins would also stall evidence capture,
  # because systemd-analyze verify opens it.) The configuration directory
  # and the unit directory must be directories this account can search and
  # write: a path under a directory it cannot search looks absent, and a
  # write there would fail only after the configuration was restored. The
  # configuration and each unit path must be absent or a regular file with
  # one name, never a link or a second name for another file: cp writes
  # through a second name into the other file, and a file with a second
  # name is not the lab's alone. Each unit file must carry the lab's
  # marker. The drop-in directory must be absent or a directory this
  # account can search, write, and list, holding at most the lab's marked
  # drop-in file, itself a regular file with one name; an empty one is
  # removed, as F5's restore leaves it. The unit files are copied with
  # cp -f, so a unit file made read-only is replaced rather than left half
  # way: the unit directory is writable, and a second name was refused. find names
  # the first entry whose name is not the lab's drop-in file, so neither
  # shell options arriving through the environment (noglob, failglob) nor
  # a name ending in a newline can hide one.
  local reset_parent;
  for reset_parent in "${configuration_file%/*}" "${apprentice_unit_file%/*}"; do
    if [ ! -d "${reset_parent}" ] || [ ! -x "${reset_parent}" ] || [ ! -w "${reset_parent}" ]; then
      say "STOP: ${reset_parent} is not a directory this account can search and write, so reset changed nothing; fix it and run reset again";
      return 1;
    fi;
  done;
  local reset_path;
  for reset_path in "${configuration_file}" "${apprentice_unit_file}" "${wellspring_unit_file}"; do
    if [ -L "${reset_path}" ] || { [ -e "${reset_path}" ] && { [ ! -f "${reset_path}" ] || [ "$(stat -c %h -- "${reset_path}" 2>/dev/null)" != "1" ]; }; }; then
      say "STOP: ${reset_path} is a link, a second name for another file, or not a regular file, so reset changed nothing; move it aside and run reset again";
      return 1;
    fi;
  done;
  for reset_path in "${apprentice_unit_file}" "${wellspring_unit_file}"; do
    if [ -e "${reset_path}" ] && ! carries_marker "${reset_path}"; then
      say "STOP: ${reset_path} was not written by this lab, so reset changed nothing; move it aside and run reset again";
      return 1;
    fi;
  done;
  if [ -L "${apprentice_dropin_directory}" ] || { [ -e "${apprentice_dropin_directory}" ] && [ ! -d "${apprentice_dropin_directory}" ]; }; then
    say "STOP: ${apprentice_dropin_directory} is a link or not a directory, so reset changed nothing; move it aside and run reset again";
    return 1;
  fi;
  if [ -d "${apprentice_dropin_directory}" ]; then
    if [ ! -x "${apprentice_dropin_directory}" ] || [ ! -w "${apprentice_dropin_directory}" ]; then
      say "STOP: ${apprentice_dropin_directory} is not a directory this account can search and write, so reset changed nothing; fix it and run reset again";
      return 1;
    fi;
    # The dot after each name keeps a trailing newline in the name from
    # being stripped by the command substitution.
    local foreign_entry;
    if ! foreign_entry="$(find "${apprentice_dropin_directory}" -mindepth 1 -maxdepth 1 ! -name "${apprentice_dropin_file##*/}" -printf '%p.' -quit 2>&1)"; then
      say "STOP: cannot list ${apprentice_dropin_directory} (${foreign_entry:-no reason given}), so reset changed nothing; fix it and run reset again";
      return 1;
    fi;
    if [ -n "${foreign_entry}" ]; then
      foreign_entry="${foreign_entry%.}";
      if [[ "${foreign_entry}" == *[![:print:]]* ]]; then
        printf -v foreign_entry '%q' "${foreign_entry}";
      fi;
      say "STOP: ${foreign_entry} was not written by this lab, so reset changed nothing; move it aside and run reset again";
      return 1;
    fi;
    if [ -L "${apprentice_dropin_file}" ] || { [ -e "${apprentice_dropin_file}" ] && { [ ! -f "${apprentice_dropin_file}" ] || [ "$(stat -c %h -- "${apprentice_dropin_file}" 2>/dev/null)" != "1" ] || ! carries_marker "${apprentice_dropin_file}"; }; }; then
      say "STOP: ${apprentice_dropin_file} is a link, a second name for another file, not a regular file, or was not written by this lab, so reset changed nothing; move it aside and run reset again";
      return 1;
    fi;
  fi;

  say "capturing evidence before anything changes";
  if ! bash "${module_directory}/scripts/evidence.sh" reset; then
    say "STOP: evidence capture failed, so the configuration, unit files, and units were not changed; fix the evidence directory and run reset again";
    return 1;
  fi;

  install -m "$(baseline_value configuration_mode)" -- "${baseline_directory}/apprentice.environment" "${configuration_file}" || return 1;
  cp -f -- "${baseline_directory}/${apprentice_unit}" "${apprentice_unit_file}" || return 1;
  cp -f -- "${baseline_directory}/${wellspring_unit}" "${wellspring_unit_file}" || return 1;
  if [ -e "${apprentice_dropin_file}" ]; then
    if ! carries_marker "${apprentice_dropin_file}"; then
      say "STOP: ${apprentice_dropin_file} was not written by this lab; left in place";
      return 1;
    fi;
    rm -f -- "${apprentice_dropin_file}" || return 1;
  fi;
  if [ -d "${apprentice_dropin_directory}" ] && ! rmdir -- "${apprentice_dropin_directory}"; then
    say "STOP: ${apprentice_dropin_directory} holds files this lab did not write; left in place";
    return 1;
  fi;
  systemctl --user daemon-reload || return 1;

  # Start each unit once. A unit already running is left alone, except the
  # apprentice, which must reread the restored configuration and unit.
  if [ "$(unit_property "${wellspring_unit}" ActiveState)" != "active" ]; then
    systemctl --user start "${wellspring_unit}" || return 1;
  fi;
  systemctl --user restart "${apprentice_unit}" || return 1;
  say "files restored from the baseline; each unit started once";
  bash "${module_directory}/scripts/scry.sh";
}

require_not_root || exit 1;
# Every action below reads the fault record, which needs these.
require_commands sed date wc cmp || exit 2;
action="${1:-}";
case "${action}" in
  list)
    list_faults;
    exit 0;
    ;;
  status)
    if ! fault="$(active_fault)"; then
      say "cannot read ${active_fault_file}, or it does not name a fault; that is not the same as no fault";
      exit 2;
    fi;
    if [ -z "${fault}" ]; then
      say "no fault active";
    elif grep -q '^blind=yes$' -- "${active_fault_file}" && [ "${2:-}" != "--reveal" ]; then
      say "a fault is active (blind; status --reveal shows which)";
    else
      say "active fault: ${fault} ($(sed -n 's/^injected_utc=//p' -- "${active_fault_file}"))";
    fi;
    exit 0;
    ;;
  inject)
    require_commands systemctl sed chmod || exit 2;
    require_user_manager || exit 2;
    choice="${2:-}";
    blind="no";
    if [ "${choice}" = "--blind" ]; then
      blind="yes";
      # shellcheck disable=SC2086  # fault_ids is a space-separated list on purpose
      set -- ${fault_ids};
      shift $((RANDOM % $#));
      choice="${1}";
    fi;
    case " ${fault_ids} " in
      *" ${choice} "*) ;;
      *) usage; exit 2 ;;
    esac;
    if ! current_fault="$(active_fault)" || [ -n "${current_fault}" ]; then
      say "refusing: a fault is already active, or its record cannot be read; one at a time (fault.sh status)";
      exit 1;
    fi;
    if ! bash "${module_directory}/scripts/check.sh" >/dev/null 2>&1; then
      say "refusing: check.sh does not pass, so there is no healthy lab to break (run it to see why)";
      exit 1;
    fi;
    record_fault "${choice}" "${blind}" || { say "could not write ${active_fault_file}"; exit 1; };
    if ! inject "${choice}"; then
      say "injection failed partway; the attempt is recorded; run fault.sh reset";
      exit 1;
    fi;
    if [ "${blind}" = "yes" ]; then
      say "a fault is active; diagnose it from evidence (bash scripts/evidence.sh)";
    else
      say "${choice} injected; diagnose it from evidence (bash scripts/evidence.sh)";
    fi;
    exit 0;
    ;;
  reset)
    require_commands systemctl install cp stat find || exit 2;
    require_user_manager || exit 2;
    reset_lab;
    exit $?;
    ;;
  *)
    usage;
    exit 2;
    ;;
esac;
