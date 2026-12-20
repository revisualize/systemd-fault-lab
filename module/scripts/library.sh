#!/usr/bin/env bash
#
# library.sh: names, paths, and checks shared by every Systemd Fault Lab script.
# Revision: 12
# Updated:  2026-12
#
# Sourced, never run. Every path is derived from the module directory, so
# the module works wherever lab.sh puts it.

# The variables below are used by the scripts that source this file.
# shellcheck disable=SC2034

# The module directory is the parent of this file's directory.
module_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)";

apprentice_unit="apprentice.service";
wellspring_unit="wellspring.service";
apprentice_port="8770";
wellspring_port="8771";
# F5 moves the apprentice here; nothing may listen on it outside F5.
fault_port="8779";

unit_directory="${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user";
apprentice_unit_file="${unit_directory}/${apprentice_unit}";
wellspring_unit_file="${unit_directory}/${wellspring_unit}";
apprentice_dropin_directory="${unit_directory}/${apprentice_unit}.d";
# The user manager also reads drop-ins from its runtime directory. A file
# there changes nothing until a reload, so only a check on disk sees it.
apprentice_runtime_dropin_directory="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/systemd/user/${apprentice_unit}.d";
wellspring_dropin_directory="${unit_directory}/${wellspring_unit}.d";
wellspring_runtime_dropin_directory="${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/systemd/user/${wellspring_unit}.d";
apprentice_dropin_file="${apprentice_dropin_directory}/50-lab-override.conf";

# Every unit file and drop-in this lab writes carries this exact line.
# teardown.sh removes only files that carry it; any other file with the
# same name is left in place and reported.
unit_marker="# Created by systemd-fault-lab; scripts/teardown.sh removes it.";

configuration_file="${module_directory}/configuration/apprentice.environment";
configuration_baseline_source="${module_directory}/configuration/apprentice.environment.baseline";
configuration_mode="600";

state_directory="${module_directory}/state";
# Directories setup.sh created outside this module, outermost first, one per
# line; teardown.sh removes them, deepest first, while they are empty.
created_directories_file="${state_directory}/created_directories.txt";
baseline_directory="${state_directory}/baseline";
active_fault_file="${state_directory}/active_fault";
evidence_root="${module_directory}/evidence";

health_url="http://127.0.0.1:${apprentice_port}/health";
health_body="apprentice-ok";

say() {
  # say MESSAGE: one line, prefixed with the script's name.
  # printf, never echo: a message can carry a health reply, and with
  # xpg_echo set through the environment echo would turn its backslash
  # escapes back into bytes.
  printf '%s: %s\n' "$(basename -- "${0}")" "${1}";
}

require_commands() {
  # require_commands NAME...: return 1, naming each one missing.
  local missing="";
  local name;
  for name in "$@"; do
    if ! command -v "${name}" >/dev/null 2>&1; then
      missing="${missing} ${name}";
    fi;
  done;
  if [ -n "${missing}" ]; then
    say "missing command(s):${missing}";
    return 1;
  fi;
  return 0;
}

require_not_root() {
  # The lab runs as an ordinary user. Root reads files whatever their mode,
  # which would hide fault F2.
  if [ "$(id -u)" = "0" ]; then
    say "refusing to run as root; run as your own user";
    return 1;
  fi;
  return 0;
}

require_user_manager() {
  if ! systemctl --user show-environment >/dev/null 2>&1; then
    say "no systemd user manager answers; on WSL2 the distribution needs systemd=true under [boot] in /etc/wsl.conf (then wsl --shutdown); otherwise open a new terminal and retry";
    return 1;
  fi;
  return 0;
}

unit_property() {
  # unit_property UNIT PROPERTY: print one property's value. Return 2 when
  # systemctl fails or its answer has no "PROPERTY=" line: an empty value
  # is only an empty value when systemd reported the property, so callers
  # check the status before they read the value.
  local output;
  local line;
  output="$(systemctl --user show "${1}" --property="${2}" 2>/dev/null)" || return 2;
  line="$(printf '%s\n' "${output}" | grep -m 1 "^${2}=")" || return 2;
  printf '%s\n' "${line#"${2}"=}";
  return 0;
}

unit_identity() {
  # unit_identity UNIT: print "MainPID/NRestarts". Return 2 when either
  # cannot be read or is not a number. MainPID 0 is a reading, not a
  # failure: systemd reports 0 while a unit has no main process, as it does
  # in the middle of a restart, and the caller compares it like any other.
  local main_pid;
  local restarts;
  main_pid="$(unit_property "${1}" MainPID)" || return 2;
  restarts="$(unit_property "${1}" NRestarts)" || return 2;
  echo "${main_pid}/${restarts}";
  [[ "${main_pid}/${restarts}" =~ ^[0-9]+/[0-9]+$ ]] || return 2;
  return 0;
}

sha256_of() {
  # sha256_of FILE: print the file's sha256, or nothing if it is unreadable.
  sha256sum -- "${1}" 2>/dev/null | cut -d' ' -f1;
}

mode_of() {
  # mode_of FILE: print the octal permission bits, for example 600.
  stat -c '%a' -- "${1}" 2>/dev/null;
}

curl_reached_service() {
  # curl_reached_service STATUS: true when curl's exit status describes the
  # service (refused 7, timed out 28, cut short 18, empty reply 52, receive
  # error 56); false for a failure on this
  # host, such as a bad option or one curl could not start.
  case "${1}" in
    7|18|28|52|56) return 0 ;;
    *) return 1 ;;
  esac;
}

health_reply() {
  # health_reply: print the HTTP status code and body on one line, as
  # "200 apprentice-ok", or "000" when nothing answered. Returns curl's
  # exit status: a transfer curl reports as failed (a body cut short, a
  # timeout) is not an answer, whatever status line arrived before it.
  local body;
  local code;
  local curl_status;
  local raw;
  # The trailing ":status" keeps command substitution from dropping the
  # body's own line breaks. A shell variable cannot hold a NUL byte, so tr
  # turns each one into byte 1 first; it shows below as \0, and a body
  # with one never matches. PIPESTATUS keeps curl's own exit status.
  raw="$(curl --silent --max-time 3 --output - --write-out '\n%{http_code}' -- "${health_url}" 2>/dev/null | tr '\000' '\001'; printf ':%s' "${PIPESTATUS[0]}")";
  curl_status="${raw##*:}";
  raw="${raw%:*}";
  code="${raw##*$'\n'}";
  body="";
  if [ "${raw}" != "${code}" ]; then
    body="${raw%$'\n'*}";
  fi;
  # Exactly one line break, the one that ends the body, goes. Any other
  # line break or carriage return stays visible, so a body split across
  # lines, ending in extra blank lines, or ending in CRLF never matches.
  # printf, never echo: echo turns backslash escapes such as \0, \n, and
  # \r back into bytes when the xpg_echo shell option arrives through the
  # environment (BASHOPTS).
  body="${body%$'\n'}";
  body="${body//$'\r'/\\r}";
  body="${body//$'\n'/\\n}";
  body="${body//$'\001'/\\0}";
  printf '%s %s\n' "${code:-000}" "${body}";
  return "${curl_status}";
}

listen_lines() {
  # listen_lines PORT: print the local address of each TCP listener on PORT.
  # Returns 2 when ss is missing or fails, so a caller never mistakes
  # "could not look" for "nothing listening".
  local output;
  if ! command -v ss >/dev/null 2>&1; then
    return 2;
  fi;
  if ! output="$(ss -H -l -n -t 2>/dev/null)"; then
    return 2;
  fi;
  if ! output="$(printf '%s\n' "${output}" | awk -v port="${1}" '{ n = split($4, part, ":"); if (part[n] == port) print $4 }')"; then
    return 2;
  fi;
  if [ -n "${output}" ]; then
    printf '%s\n' "${output}";
  fi;
  return 0;
}

carries_marker() {
  # carries_marker FILE: true when FILE has the lab's marker line.
  grep -qxF -- "${unit_marker}" "${1}" 2>/dev/null;
}

active_fault() {
  # active_fault: print the active fault ID, or nothing when no record
  # exists. Return 2 when a record exists but is not exactly what
  # read_fault_record accepts: that is not the same as no fault.
  read_fault_record || return 2;
  if [ -n "${fault_id}" ]; then
    echo "${fault_id}";
  fi;
  return 0;
}

read_fault_record() {
  # read_fault_record: set fault_id, fault_injected, and fault_record from
  # state/active_fault, or set all three empty when there is no record.
  # Return 2, with the reason in fault_problem, when anything is at that
  # path but a readable regular file of exactly the three lines fault.sh
  # writes: a fault ID, injected_utc= with a real UTC time, blind=yes or
  # blind=no. Call it directly, not in $( ), so the values reach the caller.
  local line_count;
  local blind_line;
  local canonical;
  fault_id="";
  fault_injected="";
  fault_record="";
  fault_problem="";
  if [ ! -e "${active_fault_file}" ] && [ ! -L "${active_fault_file}" ]; then
    return 0;
  fi;
  if [ -L "${active_fault_file}" ] || [ ! -f "${active_fault_file}" ]; then
    fault_problem="fault record: ${active_fault_file} is not a regular file";
    return 2;
  fi;
  if ! fault_record="$(cat -- "${active_fault_file}" 2>/dev/null)"; then
    fault_problem="fault record: cannot read ${active_fault_file}";
    return 2;
  fi;
  # $( ) drops trailing line breaks and NUL bytes, so the file must also
  # equal, byte for byte, the lines it read plus one final line break. cmp
  # fails closed: a cmp that cannot run counts as a mismatch.
  line_count="$(printf '%s\n' "${fault_record}" | wc -l)";
  if ! printf '%s\n' "${fault_record}" | cmp -s -- - "${active_fault_file}"; then
    line_count=0;
  fi;
  fault_id="$(printf '%s\n' "${fault_record}" | sed -n '1p')";
  fault_injected="$(printf '%s\n' "${fault_record}" | sed -n '2s/^injected_utc=//p')";
  blind_line="$(printf '%s\n' "${fault_record}" | sed -n '3p')";
  if ! [[ "${fault_id}" =~ ^F[1-5]$ ]]; then
    fault_problem="fault record: ${active_fault_file} does not name a fault on its first line";
    return 2;
  fi;
  if ! [[ "${fault_injected}" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$ ]]; then
    fault_problem="fault record: ${active_fault_file} has no injection time";
    return 2;
  fi;
  # The time must be a real instant: GNU date reads it back unchanged.
  canonical="$(date -u -d "${fault_injected}" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null)";
  if [ "${canonical}" != "${fault_injected}" ]; then
    fault_problem="fault record: ${active_fault_file} has an invalid injection time (${fault_injected})";
    return 2;
  fi;
  if [ "${line_count}" -ne 3 ] || ! [[ "${blind_line}" =~ ^blind=(yes|no)$ ]]; then
    fault_problem="fault record: ${active_fault_file} is not the three lines fault.sh writes";
    return 2;
  fi;
  return 0;
}

baseline_value() {
  # baseline_value KEY: print a value recorded by setup.sh.
  sed -n "s/^${1}=//p" -- "${baseline_directory}/baseline.txt" 2>/dev/null | head -n 1;
}

baseline_findings() {
  # baseline_findings: print one line per way the files differ from the
  # baseline setup.sh recorded. Return 0 none, 1 findings, 2 cannot check.
  # A lab file this user cannot read is a finding: the lab's files are the
  # user's own. A baseline that is missing, unreadable, or lacks a value
  # cannot be compared with, so that is cannot check.
  local found=0;
  local actual;
  local key;
  local pattern;
  local unit_file;
  if [ ! -f "${baseline_directory}/baseline.txt" ]; then
    echo "no baseline at ${baseline_directory}/baseline.txt; run setup.sh";
    return 2;
  fi;
  for key in configuration_mode configuration_sha256 apprentice_unit_sha256 wellspring_unit_sha256; do
    pattern='^[0-9a-f]{64}$';
    if [ "${key}" = "configuration_mode" ]; then
      pattern='^[0-7]{3,4}$';
    fi;
    if ! [[ "$(baseline_value "${key}")" =~ ${pattern} ]]; then
      echo "baseline: ${key} is missing or malformed in ${baseline_directory}/baseline.txt";
      return 2;
    fi;
  done;

  if [ ! -e "${configuration_file}" ] && [ ! -L "${configuration_file}" ]; then
    echo "configuration: ${configuration_file} is missing"; found=1;
  elif [ -L "${configuration_file}" ] || [ ! -f "${configuration_file}" ]; then
    echo "configuration: ${configuration_file} is not a regular file"; found=1;
  else
    actual="$(mode_of "${configuration_file}")";
    if [ "${actual}" != "$(baseline_value configuration_mode)" ]; then
      echo "configuration: mode is ${actual}, baseline $(baseline_value configuration_mode)"; found=1;
    fi;
    actual="$(sha256_of "${configuration_file}")";
    if [ -z "${actual}" ]; then
      echo "configuration: cannot read ${configuration_file} to compare it"; found=1;
    elif [ "${actual}" != "$(baseline_value configuration_sha256)" ]; then
      echo "configuration: contents differ from the baseline"; found=1;
    fi;
  fi;

  for key in apprentice wellspring; do
    if [ "${key}" = "apprentice" ]; then
      unit_file="${apprentice_unit_file}";
    else
      unit_file="${wellspring_unit_file}";
    fi;
    if [ ! -e "${unit_file}" ] && [ ! -L "${unit_file}" ]; then
      echo "unit: ${unit_file} is missing"; found=1;
      continue;
    fi;
    if [ -L "${unit_file}" ] || [ ! -f "${unit_file}" ]; then
      echo "unit: ${unit_file} is not a regular file"; found=1;
      continue;
    fi;
    actual="$(sha256_of "${unit_file}")";
    if [ -z "${actual}" ]; then
      echo "unit: cannot read ${unit_file} to compare it"; found=1;
    elif [ "${actual}" != "$(baseline_value "${key}_unit_sha256")" ]; then
      echo "unit: ${unit_file} differs from the baseline"; found=1;
    fi;
  done;

  # -L as well: a dangling link answers no to -e, but it is still there.
  local dropin_directory;
  for dropin_directory in "${apprentice_dropin_directory}" "${apprentice_runtime_dropin_directory}" "${wellspring_dropin_directory}" "${wellspring_runtime_dropin_directory}"; do
    if [ -e "${dropin_directory}" ] || [ -L "${dropin_directory}" ]; then
      echo "drop-in: ${dropin_directory} exists; the baseline has none"; found=1;
    fi;
  done;
  return "${found}";
}

unit_findings() {
  # unit_findings: print one line per unit not active and running.
  # Return 0 none, 1 findings, 2 cannot check.
  local found=0;
  local unit;
  local active;
  local sub;
  local state;
  for unit in "${wellspring_unit}" "${apprentice_unit}"; do
    if ! active="$(unit_property "${unit}" ActiveState)" || ! sub="$(unit_property "${unit}" SubState)"; then
      echo "state: cannot read the state of ${unit}";
      return 2;
    fi;
    state="${active} ${sub}";
    if [ "${state}" != "active running" ]; then
      echo "state: ${unit} is ${state}, expected active running"; found=1;
    fi;
  done;
  return "${found}";
}

definition_findings() {
  # definition_findings: print one line per way the definitions systemd has
  # loaded differ from the files this lab wrote: another unit file, any
  # drop-in, an edit not yet reloaded, or an APPRENTICE_ setting in the
  # manager's environment. The files can match the baseline while the
  # running definition does not. A property systemd does not report is not
  # an empty property. Return 0 none, 1 findings, 2 cannot check.
  local found=0;
  local unit;
  local unit_file;
  local value;
  local property;
  local environment;
  for unit in "${wellspring_unit}" "${apprentice_unit}"; do
    unit_file="${unit_directory}/${unit}";
    property=FragmentPath;
    if ! value="$(unit_property "${unit}" "${property}")"; then
      echo "definition: cannot read ${property} of ${unit}";
      return 2;
    fi;
    if [ "${value}" != "${unit_file}" ]; then
      echo "definition: ${unit} is loaded from '${value}', expected ${unit_file}"; found=1;
    fi;
    property=DropInPaths;
    if ! value="$(unit_property "${unit}" "${property}")"; then
      echo "definition: cannot read ${property} of ${unit}";
      return 2;
    fi;
    if [ -n "${value}" ]; then
      echo "definition: ${unit} loads ${value}; the baseline loads none"; found=1;
    fi;
    property=NeedDaemonReload;
    if ! value="$(unit_property "${unit}" "${property}")"; then
      echo "definition: cannot read ${property} of ${unit}";
      return 2;
    fi;
    if [ "${value}" != "no" ]; then
      echo "definition: ${unit} NeedDaemonReload is '${value}', expected no"; found=1;
    fi;
  done;
  if ! environment="$(systemctl --user show-environment 2>/dev/null)"; then
    echo "definition: cannot read the user manager's environment";
    return 2;
  fi;
  if printf '%s\n' "${environment}" | grep -q '^APPRENTICE_'; then
    echo "definition: the user manager's environment sets $(printf '%s\n' "${environment}" | grep '^APPRENTICE_' | cut -d= -f1 | tr '\n' ' ')"; found=1;
  fi;
  return "${found}";
}

listener_findings() {
  # listener_findings: print one line per lab port that is not listening on
  # 127.0.0.1 alone, or whose listener is not the main process of the unit
  # that should own it. A process started by hand can hold a lab port and
  # answer its health check while the unit runs somewhere else; the owner
  # check catches that. ss names a socket's processes only when it can read
  # them, so a listener with no process named cannot be checked.
  # Return 0 none, 1 findings, 2 cannot check.
  local found=0;
  local port;
  local unit;
  local lines;
  local listeners;
  local owners;
  local main_pid;
  if ! command -v ss >/dev/null 2>&1 || ! lines="$(ss -H -l -n -t -p 2>/dev/null)"; then
    echo "listeners: cannot check (ss is missing or failed)";
    return 2;
  fi;
  for port in "${wellspring_port}" "${apprentice_port}" "${fault_port}"; do
    unit="${wellspring_unit}";
    if [ "${port}" = "${apprentice_port}" ]; then
      unit="${apprentice_unit}";
    fi;
    if ! listeners="$(printf '%s\n' "${lines}" | awk -v port="${port}" '{ n = split($4, part, ":"); if (part[n] == port) print $4 }')"; then
      echo "listeners: cannot check (awk failed)";
      return 2;
    fi;
    # F5's port belongs to no unit outside F5: anything on it is a finding.
    if [ "${port}" = "${fault_port}" ]; then
      if [ -n "${listeners}" ]; then
        echo "listeners: port ${fault_port}, which only F5 uses, listens on $(echo "${listeners}" | tr '\n' ' ')"; found=1;
      fi;
      continue;
    fi;
    if [ -z "${listeners}" ]; then
      echo "listeners: nothing listens on port ${port}"; found=1;
      continue;
    fi;
    if [ "${listeners}" != "127.0.0.1:${port}" ]; then
      echo "listeners: port ${port} listens on $(echo "${listeners}" | tr '\n' ' ')"; found=1;
      continue;
    fi;
    if ! owners="$(printf '%s\n' "${lines}" | awk -v port="${port}" '{ n = split($4, part, ":"); if (part[n] != port) next; text = $0; while (match(text, /pid=[0-9]+/)) { pid = substr(text, RSTART + 4, RLENGTH - 4); if (!seen[pid]++) print pid; text = substr(text, RSTART + RLENGTH) } }')"; then
      echo "listeners: cannot check (awk failed)";
      return 2;
    fi;
    if [ -z "${owners}" ]; then
      echo "listeners: cannot check which process holds port ${port} (ss names none)";
      return 2;
    fi;
    if ! main_pid="$(unit_property "${unit}" MainPID)"; then
      echo "listeners: cannot read the main process of ${unit}";
      return 2;
    fi;
    if [ "${owners}" != "${main_pid}" ]; then
      echo "listeners: port ${port} is held by process $(echo "${owners}" | tr '\n' ' ')rather than ${unit}'s main process ${main_pid}"; found=1;
    fi;
  done;
  return "${found}";
}
