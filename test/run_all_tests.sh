#!/usr/bin/env bash
#
# run_all_tests.sh: the Systemd Fault Lab test suite.
# Revision: 23
# Updated:  2026-12
#
# Usage: bash test/run_all_tests.sh [--real]
#
# Default: runs every lab script against stand-in systemctl, ss,
# journalctl, and systemd-analyze (test/stubs/), with the real Python
# services listening on 127.0.0.1. Proves the scripts' logic.
#
# --real: no stand-ins. Runs every test that does not depend on a stand-in
# (the five faults, the wrong fixes, reset, teardown) on a real systemd user
# manager, in your lab distribution. Proves the lab on systemd. Uses the real
# unit directory, so it refuses to start if a lab unit file already exists.
#
# Each test gets its own HOME and its own copy of the module, and the run
# leaves nothing behind. Must run as an ordinary user: root reads files
# whatever their mode, which would hide fault F2.
#
# KEEP_EVIDENCE=<directory>: after each test, copy its evidence bundles
# there, one subdirectory per test, so a real run leaves its evidence behind.
#
# Exit 0 all passed; 1 any failed; 2 cannot run.

# Test functions are called by name through declare -F, which ShellCheck
# cannot follow: 0.10 and later report it as SC2329, older releases as
# SC2317. Each test sets its environment inside a subshell on purpose
# (SC2030, SC2031).
# shellcheck disable=SC2329,SC2317,SC2030,SC2031

set -u;

repository_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)";
stub_directory="${repository_directory}/test/stubs";
mode="stand-in";
if [ "${1:-}" = "--real" ]; then
  mode="real";
fi;

if [ "$(id -u)" = "0" ]; then
  echo "run_all_tests: refusing to run as root (fault F2 needs an ordinary user)";
  exit 2;
fi;
for command_name in python3 curl sha256sum; do
  if ! command -v "${command_name}" >/dev/null 2>&1; then
    echo "run_all_tests: missing ${command_name}";
    exit 2;
  fi;
done;

scratch_root="$(mktemp -d -t systemd_fault_lab_tests_XXXXXX)" || exit 2;
# A web upload stores every file without its execute bit, and the stand-ins
# are found through PATH, so the suite runs its own executable copies.
if ! { mkdir -- "${scratch_root}/stubs" && cp -- "${stub_directory}"/* "${scratch_root}/stubs/" && chmod 755 -- "${scratch_root}/stubs/"*; }; then
  echo "run_all_tests: cannot copy the stand-ins from ${stub_directory} into ${scratch_root}";
  rm -rf -- "${scratch_root}";
  exit 2;
fi;
stub_directory="${scratch_root}/stubs";
passed=0;
failed=0;
failed_names="";

# Per-test environment.
test_home="";
module="";

new_lab() {
  # new_lab NAME: a fresh HOME and a fresh module copy for one test.
  test_home="${scratch_root}/${1}";
  mkdir -p -- "${test_home}/lab";
  cp -R -- "${repository_directory}/module" "${test_home}/lab/systemd-fault-lab";
  rm -rf -- "${test_home}/lab/systemd-fault-lab/state" "${test_home}/lab/systemd-fault-lab/evidence";
  module="${test_home}/lab/systemd-fault-lab";
}

in_lab() {
  # in_lab COMMAND...: run inside the test's HOME, with stand-ins first on
  # PATH in stand-in mode.
  if [ "${mode}" = "real" ]; then
    (
      export SCRY_INTERVAL="${SCRY_INTERVAL:-2}";
      cd -- "${module}" && "$@"
    );
  else
    (
      export HOME="${test_home}";
      export XDG_CONFIG_HOME="${test_home}/.config";
      export FAKE_SYSTEMD_STATE="${test_home}/.fake_systemd";
      export XDG_RUNTIME_DIR="${test_home}/.runtime";
      export PATH="${stub_directory}:${PATH}";
      export SCRY_INTERVAL="${SCRY_INTERVAL:-0}";
      cd -- "${module}" && "$@"
    );
  fi;
}

unit_dir() {
  # The user unit directory the test's commands write to.
  if [ "${mode}" = "real" ]; then
    echo "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user";
  else
    echo "${test_home}/.config/systemd/user";
  fi;
}

settle() {
  # A real manager reports a start before the process has bound its port or
  # exited; give it two seconds. The stand-in already waits inside start.
  if [ "${mode}" = "real" ]; then
    sleep 2;
  fi;
}

newest_bundle() {
  # The evidence bundle written last in this test's module.
  find "${module}/evidence" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %p\n' 2>/dev/null | sort -n | tail -n 1 | cut -d ' ' -f 2-;
}

quiet() {
  # quiet COMMAND...: run in the lab, keeping output in last_output.
  last_output="$(in_lab "$@" 2>&1)";
  last_status=$?;
  return "${last_status}";
}

clean_lab() {
  # Stop anything a test left running, whatever state it is in.
  if [ -n "${module}" ] && [ -d "${module}" ]; then
    in_lab bash scripts/teardown.sh >/dev/null 2>&1;
    if [ -n "${KEEP_EVIDENCE:-}" ] && [ -d "${module}/evidence" ]; then
      mkdir -p -- "${KEEP_EVIDENCE}/${current_test}" && cp -R -- "${module}/evidence/." "${KEEP_EVIDENCE}/${current_test}/";
    fi;
    if [ "${mode}" = "stand-in" ]; then
      (
        export FAKE_SYSTEMD_STATE="${test_home}/.fake_systemd" XDG_CONFIG_HOME="${test_home}/.config";
        "${stub_directory}/systemctl" --user stop apprentice.service wellspring.service >/dev/null 2>&1
      );
    fi;
  fi;
}

expect_status() {
  # expect_status WANT: the last command's exit status must be WANT.
  if [ "${last_status}" != "${1}" ]; then
    echo "    expected exit ${1}, got ${last_status}";
    printf '%s\n' "${last_output}" | sed 's/^/    | /';
    return 1;
  fi;
  return 0;
}

expect_output() {
  # expect_output TEXT: the last output must contain TEXT.
  if ! printf '%s' "${last_output}" | grep -qF -- "${1}"; then
    echo "    expected output containing: ${1}";
    printf '%s\n' "${last_output}" | sed 's/^/    | /';
    return 1;
  fi;
  return 0;
}

expect_file_contains() {
  # expect_file_contains GLOB TEXT
  local matched="";
  local candidate;
  for candidate in ${1}; do
    if [ -f "${candidate}" ] && grep -qF -- "${2}" "${candidate}"; then
      matched="${candidate}";
    fi;
  done;
  if [ -z "${matched}" ]; then
    echo "    expected ${1} to contain: ${2}";
    return 1;
  fi;
  return 0;
}

run_test() {
  # run_test NAME FUNCTION. Each result line carries the local start time
  # with its offset and the seconds the test took, so a run that stalled
  # (a machine asleep, a hung command) shows where.
  local name="${1}";
  local started_clock;
  local started_seconds;
  local took;
  current_test="${name}";
  started_clock="$(date +%H:%M:%S%:z)";
  started_seconds="$(date +%s)";
  new_lab "${name}";
  if "${2}"; then
    took=$(( $(date +%s) - started_seconds ));
    echo "ok   ${name} (started ${started_clock}, ${took} s)";
    passed=$((passed + 1));
  else
    took=$(( $(date +%s) - started_seconds ));
    echo "FAIL ${name} (started ${started_clock}, ${took} s)";
    failed=$((failed + 1));
    failed_names="${failed_names} ${name}";
  fi;
  if [ "${took}" -gt 300 ]; then
    # No test here waits more than about two minutes, so this much time
    # means the run was held up, and a timing test may have failed for it.
    echo "     slow: ${name} took ${took} s; was the machine asleep or busy?";
  fi;
  clean_lab;
}

setup_lab() {
  quiet bash scripts/setup.sh && quiet bash scripts/check.sh;
}

# --- setup and check -------------------------------------------------------

test_setup_then_check_passes() {
  quiet bash scripts/setup.sh; expect_status 0 || return 1;
  expect_output "baseline recorded" || return 1;
  quiet bash scripts/check.sh; expect_status 0 || return 1;
  expect_output "PASS";
}

test_setup_twice_refused() {
  setup_lab || return 1;
  quiet bash scripts/setup.sh; expect_status 1 || return 1;
  expect_output "already exists";
}

test_setup_refuses_port_in_use() {
  python3 -c 'import socket,time; s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", 8770)); s.listen(); time.sleep(8)' &
  local holder=$!;
  sleep 0.5;
  quiet bash scripts/setup.sh;
  kill "${holder}" 2>/dev/null; wait "${holder}" 2>/dev/null;
  expect_status 1 || return 1;
  expect_output "port 8770 is already in use" || return 1;
  [ ! -e "${module}/configuration/apprentice.environment" ] || { echo "    configuration written despite refusal"; return 1; };
}

test_setup_cannot_check_ports() {
  FAKE_SS_FAIL=1 quiet bash scripts/setup.sh; expect_status 2 || return 1;
  expect_output "cannot check port";
}

test_setup_no_user_manager() {
  FAKE_SYSTEMD_DOWN=1 quiet bash scripts/setup.sh; expect_status 2 || return 1;
  expect_output "no systemd user manager answers";
}

test_setup_refuses_unsafe_path() {
  local spaced="${test_home}/lab/with space";
  mkdir -p -- "${spaced}";
  mv -- "${module}" "${spaced}/systemd-fault-lab";
  module="${spaced}/systemd-fault-lab";
  quiet bash scripts/setup.sh; expect_status 1 || return 1;
  expect_output "module path has characters";
}

test_setup_refuses_broken_unit() {
  sed -i 's|^ExecStart=/usr/bin/python3 |ExecStart=/usr/bin/python3-missing |' "${module}/units/wellspring.service.template";
  quiet bash scripts/setup.sh; expect_status 1 || return 1;
  expect_output "systemd-analyze verify reported a problem";
}

test_check_reports_health_reply() {
  setup_lab || return 1;
  quiet systemctl --user stop wellspring.service;
  settle;
  quiet bash scripts/check.sh; expect_status 1 || return 1;
  expect_output "/health answered: 503 apprentice-unhealthy";
}

lab_sh_layout() {
  # What `bash lab.sh module new` creates (lab.sh's module layout),
  # before the module's own files are copied in.
  mkdir -p -- "${module}/state" "${module}/documentation" "${module}/evidence";
  echo "module apprentice-lab created 2026-10-22T00:00:00Z by lab.sh revision 1" > "${module}/.lab-module";
  : > "${module}/state/requested_packages.txt";
  : > "${module}/state/staged_packages.txt";
  echo "# Evidence log" > "${module}/evidence/log.md";
}

test_setup_accepts_lab_sh_module_layout() {
  lab_sh_layout;
  local before;
  before="$(cd -- "${module}" && sha256sum .lab-module state/requested_packages.txt state/staged_packages.txt evidence/log.md)";
  quiet bash scripts/setup.sh; expect_status 0 || return 1;
  quiet bash scripts/teardown.sh; expect_status 0 || return 1;
  local after;
  after="$(cd -- "${module}" && sha256sum .lab-module state/requested_packages.txt state/staged_packages.txt evidence/log.md)";
  [ "${before}" = "${after}" ] || { echo "    lab.sh's files changed"; return 1; };
}

test_teardown_captures_evidence_before_clearing() {
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F1 || return 1;
  quiet bash scripts/teardown.sh; expect_status 0 || return 1;
  expect_file_contains "${module}/evidence/*-teardown/apprentice-show.txt" "ActiveState=failed";
}

test_check_catches_unit_edit() {
  setup_lab || return 1;
  echo "# edited by hand" >> "$(unit_dir)/wellspring.service";
  quiet bash scripts/check.sh; expect_status 1 || return 1;
  expect_output "wellspring.service differs from the baseline";
}

test_check_catches_apprentice_unit_edit() {
  setup_lab || return 1;
  echo "# edited by hand, not reloaded" >> "$(unit_dir)/apprentice.service";
  quiet bash scripts/check.sh; expect_status 1 || return 1;
  expect_output "apprentice.service differs from the baseline";
}

hand_started_apprentice() {
  # Start the apprentice by hand, outside the manager, the way someone
  # "just runs it in a terminal". Prints its PID.
  (
    cd -- "${module}" || exit 1;
    nohup python3 programs/apprentice.py --configuration configuration/apprentice.environment >/dev/null 2>&1 &
    echo $!;
  );
}

test_check_catches_hand_started_process() {
  setup_lab || return 1;
  quiet systemctl --user stop apprentice.service || return 1;
  local stray;
  stray="$(hand_started_apprentice)";
  sleep 1;
  quiet bash scripts/check.sh;
  kill "${stray}" 2>/dev/null;
  expect_status 1 || return 1;
  # Health and the listener look fine; only the unit state tells the truth.
  expect_output "/health answered 200 apprentice-ok" || return 1;
  expect_output "apprentice.service is inactive dead";
}

test_teardown_stops_on_leftover_listener() {
  setup_lab || return 1;
  quiet systemctl --user stop apprentice.service || return 1;
  local stray;
  stray="$(hand_started_apprentice)";
  sleep 1;
  quiet bash scripts/teardown.sh;
  kill "${stray}" 2>/dev/null;
  expect_status 1 || return 1;
  expect_output "STOP: port 8770 still has a listener";
}

test_check_catches_wildcard_listener() {
  setup_lab || return 1;
  FAKE_SS_WILDCARD=8770 quiet bash scripts/check.sh; expect_status 1 || return 1;
  expect_output "port 8770 listens on 0.0.0.0:8770";
}

test_check_cannot_check_is_failure() {
  setup_lab || return 1;
  FAKE_SS_FAIL=1 quiet bash scripts/check.sh; expect_status 1 || return 1;
  expect_output "cannot check";
}

# --- each fault: injected, seen in evidence, not cleared until fixed --------

inject_and_confirm() {
  # inject_and_confirm ID: inject, then check and scry must both fail.
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject "${1}"; expect_status 0 || return 1;
  settle;
  quiet bash scripts/check.sh; expect_status 1 || return 1;
  quiet bash scripts/scry.sh; expect_status 1 || return 1;
  expect_output "NOT CLEAR" || return 1;
  quiet bash scripts/fault.sh status --reveal; expect_output "active fault: ${1}" || return 1;
  quiet bash scripts/evidence.sh; expect_status 0;
}

scry_clears() {
  # scry_clears ID: scry must pass and clear the fault.
  settle;
  quiet bash scripts/scry.sh; expect_status 0 || return 1;
  expect_output "CLEAR: ${1} recovered and verified" || return 1;
  quiet bash scripts/fault.sh status; expect_output "no fault active" || return 1;
  expect_file_contains "${module}/state/fault_history.log" "cleared ${1}";
}

still_active() {
  # still_active ID: a failed scry must leave the fault on record.
  quiet bash scripts/fault.sh status --reveal;
  expect_output "active fault: ${1}";
}

test_f1_configuration() {
  inject_and_confirm F1 || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-journal.txt" "APPRENTICE_MODE is not one of" || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-show.txt" "ExecMainStatus=2" || return 1;
  expect_file_contains "${module}/evidence/*/configuration-diff.txt" "+APPRENTICE_MODE=invalid" || return 1;
  # The narrow fix: restore the one value, then start once.
  sed -i 's/^APPRENTICE_MODE=.*/APPRENTICE_MODE=steady/' "${module}/configuration/apprentice.environment";
  quiet systemctl --user start apprentice.service || return 1;
  scry_clears F1;
}

test_f1_restart_without_fixing_does_not_clear() {
  inject_and_confirm F1 || return 1;
  quiet systemctl --user restart apprentice.service;
  settle;
  quiet bash scripts/scry.sh; expect_status 1 || return 1;
  expect_output "configuration: contents differ from the baseline" || return 1;
  still_active F1;
}

test_f2_access() {
  inject_and_confirm F2 || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-journal.txt" "permission denied" || return 1;
  expect_file_contains "${module}/evidence/*/metadata.txt" "--w-------" || return 1;
  expect_file_contains "${module}/evidence/*/configuration-diff.txt" "not readable" || return 1;
  chmod 600 "${module}/configuration/apprentice.environment";
  quiet systemctl --user start apprentice.service || return 1;
  scry_clears F2;
}

test_f2_widened_mode_does_not_clear() {
  inject_and_confirm F2 || return 1;
  chmod 644 "${module}/configuration/apprentice.environment";
  quiet systemctl --user start apprentice.service;
  settle;
  quiet bash scripts/scry.sh; expect_status 1 || return 1;
  expect_output "configuration: mode is 644, baseline 600" || return 1;
  still_active F2;
}

test_scry_catches_leftover_dropin() {
  inject_and_confirm F5 || return 1;
  # Emptied instead of removed: the port is right again, but the directory
  # is still there for the next person to wonder about.
  printf '%s\n' "# Created by systemd-fault-lab; scripts/teardown.sh removes it." > "$(unit_dir)/apprentice.service.d/50-lab-override.conf";
  quiet systemctl --user daemon-reload || return 1;
  quiet systemctl --user restart apprentice.service || return 1;
  settle;
  quiet bash scripts/scry.sh; expect_status 1 || return 1;
  expect_output "drop-in:" || return 1;
  still_active F5;
}

test_f3_unit_definition() {
  inject_and_confirm F3 || return 1;
  expect_file_contains "${module}/evidence/*/unit-verify.txt" "is not executable" || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-show.txt" "ExecMainStatus=203" || return 1;
  cp "${module}/state/baseline/apprentice.service" "$(unit_dir)/apprentice.service";
  quiet systemctl --user daemon-reload || return 1;
  quiet systemctl --user start apprentice.service || return 1;
  scry_clears F3;
}

test_f4_dependency() {
  inject_and_confirm F4 || return 1;
  expect_file_contains "${module}/evidence/*/health.txt" "503 apprentice-unhealthy: wellspring unreachable" || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-show.txt" "ActiveState=active" || return 1;
  expect_file_contains "${module}/evidence/*/wellspring-show.txt" "ActiveState=inactive" || return 1;
  # The fix is the dependency, not the apprentice.
  quiet systemctl --user start wellspring.service || return 1;
  scry_clears F4;
}

test_f5_effective_definition() {
  inject_and_confirm F5 || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-effective.txt" "Environment=APPRENTICE_PORT=8779" || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-show.txt" "ActiveState=active" || return 1;
  expect_file_contains "${module}/evidence/*/health.txt" "answered: 000" || return 1;
  expect_file_contains "${module}/evidence/*/apprentice-journal.txt" "taken from the environment" || return 1;
  rm -rf "$(unit_dir)/apprentice.service.d";
  quiet systemctl --user daemon-reload || return 1;
  quiet systemctl --user restart apprentice.service || return 1;
  scry_clears F5;
}

test_f5_dropin_removed_without_reload_does_not_clear() {
  inject_and_confirm F5 || return 1;
  rm -rf "$(unit_dir)/apprentice.service.d";
  quiet systemctl --user restart apprentice.service;
  settle;
  quiet bash scripts/scry.sh; expect_status 1 || return 1;
  expect_output "nothing listens on port 8770" || return 1;
  still_active F5;
}

reset_clears() {
  inject_and_confirm "${1}" || return 1;
  quiet bash scripts/fault.sh reset; expect_status 0 || return 1;
  expect_output "CLEAR: ${1} recovered and verified" || return 1;
  expect_file_contains "${module}/evidence/*-reset/environment.txt" "fault_on_record=${1}" || return 1;
  quiet bash scripts/check.sh; expect_status 0;
}

test_reset_f1() { reset_clears F1; }
test_reset_f2() { reset_clears F2; }
test_reset_f3() { reset_clears F3; }
test_reset_f4() { reset_clears F4; }
test_reset_f5() { reset_clears F5; }

# --- the one-fault rule and blind mode --------------------------------------

test_inject_refused_while_fault_active() {
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F4 || return 1;
  quiet bash scripts/fault.sh inject F1; expect_status 1 || return 1;
  expect_output "a fault is already active";
}

test_inject_refused_on_unhealthy_lab() {
  setup_lab || return 1;
  quiet systemctl --user stop wellspring.service;
  settle;
  quiet bash scripts/fault.sh inject F1; expect_status 1 || return 1;
  expect_output "check.sh does not pass" || return 1;
  [ ! -e "${module}/state/active_fault" ] || { echo "    fault recorded despite refusal"; return 1; };
}

test_inject_rejects_unknown_fault() {
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F9; expect_status 2 || return 1;
  expect_output "bash scripts/fault.sh inject F1|F2|F3|F4|F5";
}

test_blind_hides_until_revealed() {
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject --blind; expect_status 0 || return 1;
  expect_output "a fault is active;" || return 1;
  quiet bash scripts/fault.sh status; expect_output "blind" || return 1;
  quiet bash scripts/fault.sh status --reveal; expect_output "active fault: F";
}

# --- scry, evidence, teardown ------------------------------------------------

test_scry_rejects_bad_window() {
  # Each value is checked on its own: a word, zero checks, a negative
  # interval, a value with a newline, and one too large for the shell to
  # compare are all refused before anything is checked.
  setup_lab || return 1;
  SCRY_CHECKS=zero quiet bash scripts/scry.sh; expect_status 2 || return 1;
  expect_output "SCRY_CHECKS must be a whole number" || return 1;
  SCRY_CHECKS=0 quiet bash scripts/scry.sh; expect_status 2 || return 1;
  SCRY_INTERVAL=-1 quiet bash scripts/scry.sh; expect_status 2 || return 1;
  SCRY_CHECKS=$'3\n4' quiet bash scripts/scry.sh; expect_status 2 || return 1;
  expect_output "SCRY_CHECKS must be a whole number" || return 1;
  SCRY_CHECKS=999999999999999999999999999999 SCRY_INTERVAL=0 quiet bash scripts/scry.sh; expect_status 2 || return 1;
  expect_output "SCRY_CHECKS must be a whole number" || return 1;
  # A leading zero is refused for both, and the message says so.
  SCRY_CHECKS=05 quiet bash scripts/scry.sh; expect_status 2 || return 1;
  SCRY_INTERVAL=015 quiet bash scripts/scry.sh; expect_status 2 || return 1;
  expect_output "without leading zeros" || return 1;
  case "${last_output}" in *CLEAR*) echo "    a refused window still printed CLEAR"; return 1;; esac;
}

test_scry_clean_lab_clear() {
  setup_lab || return 1;
  SCRY_CHECKS=2 quiet bash scripts/scry.sh; expect_status 0 || return 1;
  expect_output "no fault was active";
}

test_scry_waits_for_listeners() {
  setup_lab || return 1;
  # An ss that sees nothing for its first call (one call per check of both
  # lab ports), as on a real host in the moment between a start request and
  # the program binding its port.
  local fake_bin="${test_home}/slow_listener_bin";
  local counter="${test_home}/slow_listener_count";
  # The ss it hands over to, and the search path: in real mode the real ss
  # and the real systemctl, so scry still reaches the user manager; in
  # stand-in mode the stand-ins.
  local real_ss search_path;
  if [ "${mode}" = "real" ]; then
    real_ss="$(command -v ss)" || { echo "    ss not found"; return 1; };
    search_path="${fake_bin}:${PATH}";
  else
    real_ss="${stub_directory}/ss";
    search_path="${fake_bin}:${stub_directory}:${PATH}";
  fi;
  mkdir -p -- "${fake_bin}";
  printf '0\n' > "${counter}";
  # The single quotes are deliberate: this writes a script, unexpanded.
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\ncount="$(cat "%s")"\nprintf "%%s\\n" "$((count + 1))" > "%s"\nif [ "${count}" -lt 1 ]; then exit 0; fi\nexec "%s" "$@"\n' "${counter}" "${counter}" "${real_ss}" > "${fake_bin}/ss";
  chmod +x "${fake_bin}/ss";
  last_output="$(in_lab env PATH="${search_path}" SCRY_CHECKS=1 bash scripts/scry.sh 2>&1)";
  last_status=$?;
  expect_status 0 || return 1;
  expect_output "listeners ready after 2 check(s)" || return 1;
  expect_output "no fault was active";
}

scry_with_change_in_window() {
  # scry_with_change_in_window COMMAND...: run a three-check scry and run
  # COMMAND once scry has printed check 1, so the change lands between
  # check 1 and check 2 however long the checks before the window take. A
  # fixed delay raced those checks on a slower machine and changed the lab
  # before the window opened.
  local scry_output_file="${test_home}/scry_output.txt";
  local scry_pid;
  local waited=0;
  : > "${scry_output_file}";
  SCRY_CHECKS=3 SCRY_INTERVAL=2 in_lab bash scripts/scry.sh > "${scry_output_file}" 2>&1 &
  scry_pid=$!;
  while ! grep -q 'scry.sh: ok   check 1 of 3' -- "${scry_output_file}"; do
    if ! kill -0 "${scry_pid}" 2>/dev/null || [ "${waited}" -ge 600 ]; then
      break;
    fi;
    sleep 0.1;
    waited=$((waited + 1));
  done;
  if grep -q 'scry.sh: ok   check 1 of 3' -- "${scry_output_file}"; then
    "$@";
  else
    echo "    scry never reached check 1, so the change was not made";
  fi;
  wait "${scry_pid}";
  last_status=$?;
  last_output="$(cat -- "${scry_output_file}")";
  return "${last_status}";
}

restart_apprentice_quietly() {
  in_lab systemctl --user restart apprentice.service >/dev/null 2>&1;
}

change_configuration_file() {
  printf '# changed during the window\n' >> "${module}/configuration/apprentice.environment";
}

test_scry_catches_restart_in_window() {
  setup_lab || return 1;
  # A restart during the window changes MainPID; it comes after check 1.
  scry_with_change_in_window restart_apprentice_quietly;
  expect_status 1 || return 1;
  expect_output "a unit stopped or restarted";
}

test_scry_catches_configuration_change_in_window() {
  # Round 2: the running apprentice keeps answering after its configuration file
  # changes, so only a recheck inside the window catches the change.
  setup_lab || return 1;
  scry_with_change_in_window change_configuration_file;
  expect_status 1 || return 1;
  expect_output "FAIL check 2:" || return 1;
  expect_output "NOT CLEAR";
}

test_scry_refuses_unrecorded_clearance() {
  # The lab holds, but the clearance cannot be written: scry must not say
  # CLEAR or "recorded", and the fault stays on record.
  inject_and_confirm F1 || return 1;
  sed -i 's/^APPRENTICE_MODE=.*/APPRENTICE_MODE=steady/' "${module}/configuration/apprentice.environment";
  quiet systemctl --user start apprentice.service || return 1;
  settle;
  # No clearance yet, so no history file: a directory in its place makes
  # the append fail.
  [ ! -e "${module}/state/fault_history.log" ] || { echo "    a history file exists before any clearance"; return 1; };
  mkdir -- "${module}/state/fault_history.log" || return 1;
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  local seen_status="${last_status}";
  local seen="${last_output}";
  rmdir -- "${module}/state/fault_history.log";
  last_status="${seen_status}";
  last_output="${seen}";
  expect_status 2 || return 1;
  expect_output "the clearance could not be written" || return 1;
  case "${last_output}" in *"CLEAR: F1"*) echo "    scry said CLEAR without recording it"; return 1;; esac;
  still_active F1;
}

test_scry_catches_loaded_dropin() {
  # A drop-in removed from disk without a reload is still part of the
  # definition systemd runs. This one changes nothing the other checks see:
  # the port, the files, and the health check are all as the baseline.
  setup_lab || return 1;
  mkdir -p -- "$(unit_dir)/apprentice.service.d" || return 1;
  printf '[Service]\nEnvironment=APPRENTICE_MODE=steady\n' > "$(unit_dir)/apprentice.service.d/60-test.conf";
  quiet systemctl --user daemon-reload || return 1;
  quiet systemctl --user restart apprentice.service || return 1;
  rm -rf -- "$(unit_dir)/apprentice.service.d";
  settle;
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  local seen_status="${last_status}";
  local seen="${last_output}";
  quiet systemctl --user daemon-reload;
  quiet systemctl --user restart apprentice.service;
  last_status="${seen_status}";
  last_output="${seen}";
  expect_status 1 || return 1;
  expect_output "definition: apprentice.service loads" || return 1;
  expect_output "NOT CLEAR";
}

test_scry_catches_manager_environment() {
  # An APPRENTICE_ value in the user manager's environment reaches the unit
  # without any file showing it. This one matches the baseline port, so only
  # the definition check can see it.
  setup_lab || return 1;
  quiet systemctl --user set-environment APPRENTICE_PORT=8770 || return 1;
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  local seen_status="${last_status}";
  local seen="${last_output}";
  quiet systemctl --user unset-environment APPRENTICE_PORT;
  last_status="${seen_status}";
  last_output="${seen}";
  expect_status 1 || return 1;
  expect_output "definition: the user manager's environment sets APPRENTICE_PORT";
}

fixed_f1_lab() {
  # fixed_f1_lab: F1 injected, then recovered by hand, ready for scry.
  inject_and_confirm F1 || return 1;
  sed -i 's/^APPRENTICE_MODE=.*/APPRENTICE_MODE=steady/' "${module}/configuration/apprentice.environment";
  quiet systemctl --user start apprentice.service || return 1;
  settle;
}

test_scry_cannot_check_failed_property() {
  # A property the manager did not report is not an empty property: a
  # failed read ends the run as CANNOT CHECK, never as a pass ("no
  # drop-in") and never as a finding about a definition nobody read.
  setup_lab || return 1;
  local property;
  for property in DropInPaths NeedDaemonReload FragmentPath ActiveState MainPID; do
    FAKE_SYSTEMCTL_FAIL_PROPERTY="${property}" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
    expect_status 2 || { echo "    property ${property}"; return 1; };
    expect_output "CANNOT CHECK" || return 1;
    case "${last_output}" in *"scry.sh: CLEAR"*) echo "    ${property}: scry said CLEAR"; return 1;; esac;
  done;
}

test_scry_rejects_failed_health_transfer() {
  # curl can print a status line and part of a body and still report the
  # transfer failed (exit 18, a body cut short). That is not an answer.
  setup_lab || return 1;
  local wrapper="${test_home}/curl_cut_short";
  local real_curl;
  real_curl="$(command -v curl)" || { echo "    curl not found"; return 1; };
  mkdir -p -- "${wrapper}";
  printf '#!/usr/bin/env bash\n"%s" "$@"\nexit 18\n' "${real_curl}" > "${wrapper}/curl";
  chmod 755 -- "${wrapper}/curl";
  PATH="${wrapper}:${PATH}" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  expect_status 1 || return 1;
  expect_output "the health request failed (curl exit 18)" || return 1;
  expect_output "NOT CLEAR" || return 1;
  # A complete transfer of the wrong answer fails too, even when every
  # other check holds.
  printf '#!/usr/bin/env bash\nprintf "apprentice-unhealthy: stand-in\\n503"\nexit 0\n' > "${wrapper}/curl";
  PATH="${wrapper}:${PATH}" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  expect_status 1 || return 1;
  expect_output "health answered 503 apprentice-unhealthy: stand-in";
}

test_scry_refuses_bad_fault_record() {
  # A fault record that cannot be read, is empty, or has no injection time
  # is not "no fault": scry says CANNOT CHECK, records nothing, and leaves
  # the record where it is.
  fixed_f1_lab || return 1;
  local record="${module}/state/active_fault";
  local saved;
  saved="$(cat -- "${record}")" || return 1;
  local variant;
  for variant in unreadable empty no_time; do
    printf '%s\n' "${saved}" > "${record}";
    case "${variant}" in
      unreadable) chmod 000 -- "${record}";;
      empty) : > "${record}";;
      no_time) printf 'F1\n' > "${record}";;
    esac;
    SCRY_CHECKS=1 quiet bash scripts/scry.sh;
    chmod 644 -- "${record}";
    expect_status 2 || { echo "    variant ${variant}"; return 1; };
    expect_output "CANNOT CHECK fault record" || return 1;
    if [ "${variant}" = "no_time" ]; then
      expect_output "has no injection time" || return 1;
    fi;
    [ -e "${record}" ] || { echo "    ${variant}: the record was removed"; return 1; };
    if [ -e "${module}/state/fault_history.log" ] && grep -q 'cleared' -- "${module}/state/fault_history.log"; then
      echo "    ${variant}: a clearance was recorded"; return 1;
    fi;
  done;
  printf '%s\n' "${saved}" > "${record}";
  scry_clears F1;
}

test_scry_refuses_malformed_baseline() {
  # Two empty values are not two equal checksums. A baseline missing a
  # value cannot be compared with; a unit file this user cannot read is a
  # finding.
  setup_lab || return 1;
  local baseline="${module}/state/baseline/baseline.txt";
  local unit_file;
  local unit_mode;
  unit_file="$(unit_dir)/apprentice.service";
  unit_mode="$(stat -c '%a' -- "${unit_file}")" || return 1;
  cp -- "${baseline}" "${baseline}.saved" || return 1;
  sed -i '/^apprentice_unit_sha256=/d' -- "${baseline}";
  chmod 000 -- "${unit_file}";
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  chmod "${unit_mode}" -- "${unit_file}";
  expect_status 2 || return 1;
  expect_output "apprentice_unit_sha256 is missing or malformed" || return 1;
  cp -- "${baseline}.saved" "${baseline}" || return 1;
  chmod 000 -- "${unit_file}";
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  chmod "${unit_mode}" -- "${unit_file}";
  expect_status 1 || return 1;
  expect_output "cannot read ${unit_file} to compare it";
}

test_scry_catches_listener_owned_by_another_process() {
  # F5 half recovered: the drop-in removed and the manager reloaded, but
  # the unit not restarted, so its process still listens on 8779. An
  # apprentice started by hand takes 8770 and answers the health check.
  # Files, definitions, unit states, addresses, and health all look right;
  # only the owner of port 8770 shows the unit is not the one answering.
  inject_and_confirm F5 || return 1;
  rm -rf -- "$(unit_dir)/apprentice.service.d";
  quiet systemctl --user daemon-reload || return 1;
  local stray;
  stray="$(hand_started_apprentice)";
  sleep 1;
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  local seen_status="${last_status}";
  local seen="${last_output}";
  kill "${stray}" 2>/dev/null;
  last_status="${seen_status}";
  last_output="${seen}";
  expect_status 1 || return 1;
  expect_output "port 8770 is held by process ${stray} rather than apprentice.service's main process" || return 1;
  still_active F5;
}

test_scry_cannot_check_when_awk_fails() {
  # A listener look whose parsing failed is not "nothing listening".
  setup_lab || return 1;
  local broken="${test_home}/broken_awk";
  mkdir -p -- "${broken}";
  printf '#!/bin/sh\nexit 2\n' > "${broken}/awk";
  chmod 755 -- "${broken}/awk";
  PATH="${broken}:${PATH}" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  expect_status 2 || return 1;
  expect_output "CANNOT CHECK listeners: cannot check (awk failed)";
}

test_check_catches_manager_environment() {
  # check.sh is the gate fault.sh trusts: it runs the definition finder
  # too, so a manager environment scry rejects is not a healthy lab here.
  setup_lab || return 1;
  quiet systemctl --user set-environment APPRENTICE_PORT=8770 || return 1;
  quiet bash scripts/check.sh;
  local seen_status="${last_status}";
  local seen="${last_output}";
  quiet systemctl --user unset-environment APPRENTICE_PORT;
  last_status="${seen_status}";
  last_output="${seen}";
  expect_status 1 || return 1;
  expect_output "definition: the user manager's environment sets APPRENTICE_PORT";
}

test_scry_stops_when_readiness_query_fails() {
  # An ss that fails once and then works is not a slow start: the failed
  # look ends the run as CANNOT CHECK before the window opens.
  setup_lab || return 1;
  FAKE_SS_FAIL_ONCE="${test_home}/ss_failed_once" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  expect_status 2 || return 1;
  [ -e "${test_home}/ss_failed_once" ] || { echo "    the stand-in ss never failed"; return 1; };
  expect_output "CANNOT CHECK listeners: cannot check (ss is missing or failed)" || return 1;
  case "${last_output}" in *"scry.sh: CLEAR"*) echo "    scry said CLEAR"; return 1;; esac;
}

test_scry_refuses_invalid_fault_record_shape() {
  # The record must be the three lines fault.sh writes, with a real UTC
  # time. An impossible time, an extra or repeated line, a bad blind line,
  # trailing blank lines, a NUL byte, a dangling link, or a directory is
  # not "no fault" and not a fault scry may clear.
  fixed_f1_lab || return 1;
  local record="${module}/state/active_fault";
  local saved;
  saved="$(cat -- "${record}")" || return 1;
  local variant;
  for variant in impossible_date impossible_time extra_line duplicate_time bad_blind trailing_blank nul_byte nul_last no_final_break dangling directory; do
    rm -rf -- "${record}";
    printf '%s\n' "${saved}" > "${record}";
    case "${variant}" in
      impossible_date) printf 'F1\ninjected_utc=2026-99-99T10:00:00Z\nblind=no\n' > "${record}";;
      impossible_time) printf 'F1\ninjected_utc=2026-12-13T99:99:99Z\nblind=no\n' > "${record}";;
      extra_line) printf '%s\nnote=hand edit\n' "${saved}" > "${record}";;
      duplicate_time) printf 'F1\ninjected_utc=2026-12-13T10:00:00Z\ninjected_utc=2026-12-13T11:00:00Z\n' > "${record}";;
      bad_blind) printf 'F1\ninjected_utc=2026-12-13T10:00:00Z\nblind=maybe\n' > "${record}";;
      trailing_blank) printf '%s\n\n\n' "${saved}" > "${record}";;
      nul_byte) printf 'F1\n\000injected_utc=2026-12-13T10:00:00Z\nblind=no\n' > "${record}";;
      nul_last) printf 'F1\ninjected_utc=2026-12-13T10:00:00Z\nblind=no\000' > "${record}";;
      no_final_break) printf 'F1\ninjected_utc=2026-12-13T10:00:00Z\nblind=no' > "${record}";;
      dangling) rm -f -- "${record}"; ln -s -- "${module}/state/no_such_record" "${record}";;
      directory) rm -f -- "${record}"; mkdir -- "${record}";;
    esac;
    SCRY_CHECKS=1 quiet bash scripts/scry.sh;
    expect_status 2 || { echo "    variant ${variant}"; return 1; };
    expect_output "CANNOT CHECK fault record" || { echo "    variant ${variant}"; return 1; };
    if [ -e "${module}/state/fault_history.log" ] && grep -q 'cleared' -- "${module}/state/fault_history.log"; then
      echo "    ${variant}: a clearance was recorded"; return 1;
    fi;
    quiet bash scripts/check.sh;
    expect_status 1 || { echo "    check.sh, variant ${variant}"; return 1; };
    expect_output "FAIL fault record:" || { echo "    check.sh, variant ${variant}"; return 1; };
  done;
  rm -rf -- "${record}";
  printf '%s\n' "${saved}" > "${record}";
  scry_clears F1;
}

test_scry_cannot_check_local_curl_failure() {
  # curl exit 2 is a failure on this host (it could not start), not an
  # answer from the service: CANNOT CHECK, not NOT CLEAR.
  setup_lab || return 1;
  local wrapper="${test_home}/curl_local_failure";
  mkdir -p -- "${wrapper}";
  printf '#!/usr/bin/env bash\nexit 2\n' > "${wrapper}/curl";
  chmod 755 -- "${wrapper}/curl";
  PATH="${wrapper}:${PATH}" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  expect_status 2 || return 1;
  expect_output "curl failed on this host (exit 2)" || return 1;
  PATH="${wrapper}:${PATH}" quiet bash scripts/check.sh;
  expect_status 1 || return 1;
  expect_output "curl failed on this host (exit 2); cannot check health";
}

test_scry_rejects_split_health_body() {
  # Only the break that ends the body is dropped: "apprentice-" and "ok"
  # on two lines, extra blank lines after it, a CRLF ending, or a NUL byte
  # after the body is a different answer.
  setup_lab || return 1;
  local wrapper="${test_home}/curl_split_body";
  local variant;
  local body;
  local shown;
  mkdir -p -- "${wrapper}";
  for variant in split trailing_blank crlf nul; do
    case "${variant}" in
      split) body='apprentice-\\nok\\n'; shown='apprentice-\nok';;
      trailing_blank) body='apprentice-ok\\n\\n\\n'; shown='apprentice-ok\n\n';;
      crlf) body='apprentice-ok\\r\\n'; shown='apprentice-ok\r';;
      nul) body='apprentice-ok\\000\\n'; shown='apprentice-ok\0';;
    esac;
    printf '#!/usr/bin/env bash\nprintf "%s\\n200"\nexit 0\n' "${body}" > "${wrapper}/curl";
    chmod 755 -- "${wrapper}/curl";
    PATH="${wrapper}:${PATH}" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
    expect_status 1 || { echo "    variant ${variant}"; return 1; };
    expect_output "${shown}" || { echo "    variant ${variant}"; return 1; };
    PATH="${wrapper}:${PATH}" quiet bash scripts/check.sh;
    expect_status 1 || { echo "    check.sh, variant ${variant}"; return 1; };
    # With xpg_echo arriving through the environment, an echo would turn
    # the shown \0 or \n back into bytes that command substitution drops.
    PATH="${wrapper}:${PATH}" SCRY_CHECKS=1 quiet env BASHOPTS=xpg_echo bash scripts/scry.sh;
    expect_status 1 || { echo "    xpg_echo, variant ${variant}"; return 1; };
    expect_output "health answered 200 ${shown}" || { echo "    xpg_echo message, variant ${variant}"; return 1; };
    if [ "${variant}" = "nul" ]; then
      PATH="${wrapper}:${PATH}" quiet env BASHOPTS=xpg_echo bash scripts/evidence.sh xpg-echo;
      expect_status 0 || return 1;
      grep -qF -- "answered: 200 ${shown} (curl exit 0)" "$(newest_bundle)/health.txt" || { echo "    health.txt lost the shown reply under xpg_echo"; return 1; };
    fi;
  done;
  # The same option must not turn a healthy reply into a refusal.
  printf '#!/usr/bin/env bash\nprintf "apprentice-ok\\n200"\nexit 0\n' > "${wrapper}/curl";
  PATH="${wrapper}:${PATH}" SCRY_CHECKS=1 quiet env BASHOPTS=xpg_echo bash scripts/scry.sh;
  expect_status 0 || { echo "    xpg_echo, healthy reply"; return 1; };
  expect_output "scry.sh: CLEAR" || return 1;
}

test_scry_cannot_check_missing_property() {
  # systemctl succeeded but left out the property asked for. That is not
  # an empty property: no drop-in must not be read from silence.
  setup_lab || return 1;
  local property;
  for property in DropInPaths NeedDaemonReload FragmentPath MainPID; do
    FAKE_SYSTEMCTL_MISSING_PROPERTY="${property}" SCRY_CHECKS=1 quiet bash scripts/scry.sh;
    expect_status 2 || { echo "    property ${property}"; return 1; };
    expect_output "CANNOT CHECK" || return 1;
  done;
}

test_scry_catches_listener_on_fault_port() {
  # F5 half undone: the apprentice is back on 8770 under its unit, but a
  # process still holds 8779. That port is the lab's; nothing may listen
  # on it outside F5.
  setup_lab || return 1;
  local stray;
  stray="$(cd -- "${module}" && { nohup python3 -c 'import socket,time
s=socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1); s.bind(("127.0.0.1", 8779)); s.listen(1); time.sleep(120)' >/dev/null 2>&1 & echo $!; })";
  sleep 1;
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  local seen_status="${last_status}";
  local seen="${last_output}";
  quiet bash scripts/check.sh;
  local check_status="${last_status}";
  kill "${stray}" 2>/dev/null;
  last_status="${seen_status}";
  last_output="${seen}";
  expect_status 1 || return 1;
  expect_output "port 8779, which only F5 uses, listens on 127.0.0.1:8779" || return 1;
  [ "${check_status}" -eq 1 ] || { echo "    check.sh exited ${check_status}"; return 1; };
}

test_scry_catches_linked_lab_files() {
  # The unit files must be the lab's own regular files.
  # A link to a copy has the right checksum and still is not the file the
  # baseline recorded; a dangling drop-in link is still a drop-in.
  setup_lab || return 1;
  local unit_file;
  unit_file="$(unit_dir)/wellspring.service";
  cp -- "${unit_file}" "${test_home}/copy.service" || return 1;
  mv -- "${unit_file}" "${unit_file}.saved" || return 1;
  ln -s -- "${test_home}/copy.service" "${unit_file}";
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  rm -f -- "${unit_file}";
  mv -- "${unit_file}.saved" "${unit_file}" || return 1;
  expect_status 1 || return 1;
  expect_output "unit: ${unit_file} is not a regular file" || return 1;
  ln -s -- "${test_home}/nowhere" "$(unit_dir)/apprentice.service.d";
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  rm -f -- "$(unit_dir)/apprentice.service.d";
  expect_status 1 || return 1;
  expect_output "apprentice.service.d exists; the baseline has none";
}

test_scry_catches_runtime_dropin() {
  # A drop-in in the user manager's runtime directory changes nothing until
  # a reload, and systemd reports no drop-in and no reload pending, so only
  # a look at the directory finds it. A persistent wellspring drop-in is a
  # finding too, whatever systemd reports about a pending reload.
  setup_lab || return 1;
  local runtime_base;
  local directory;
  local seen_status;
  local seen;
  local check_status;
  # shellcheck disable=SC2016 # expanded by the inner shell, inside the lab
  runtime_base="$(in_lab bash -c 'printf "%s" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"')/systemd/user";
  for directory in "${runtime_base}/apprentice.service.d" "${runtime_base}/wellspring.service.d" "$(unit_dir)/wellspring.service.d"; do
    mkdir -p -- "${directory}" || return 1;
    printf '[Service]\nEnvironment=WELLSPRING_NOTE=lab\n' > "${directory}/60-extra.conf";
    SCRY_CHECKS=1 quiet bash scripts/scry.sh;
    seen_status="${last_status}";
    seen="${last_output}";
    quiet bash scripts/check.sh;
    check_status="${last_status}";
    rm -f -- "${directory}/60-extra.conf";
    rmdir -- "${directory}";
    last_status="${seen_status}";
    last_output="${seen}";
    expect_status 1 || { echo "    ${directory}"; return 1; };
    expect_output "drop-in: ${directory} exists; the baseline has none" || return 1;
    [ "${check_status}" -eq 1 ] || { echo "    check.sh exited ${check_status} for ${directory}"; return 1; };
  done;
}

test_scry_refuses_record_changed_in_window() {
  # A fault record that changes while the window runs is not the one that
  # was watched: scry must not clear it. A sleep that rewrites the record
  # before pausing makes the change land between two checks.
  fixed_f1_lab || return 1;
  local fake_bin="${test_home}/record_changing_sleep";
  local real_sleep;
  real_sleep="$(command -v sleep)" || return 1;
  mkdir -p -- "${fake_bin}";
  printf '#!/usr/bin/env bash
printf "F1\\ninjected_utc=2000-01-01T00:00:00Z\\nblind=no\\n" > "%s"
exec "%s" "$@"
' "${module}/state/active_fault" "${real_sleep}" > "${fake_bin}/sleep";
  chmod 755 -- "${fake_bin}/sleep";
  PATH="${fake_bin}:${PATH}" SCRY_CHECKS=2 SCRY_INTERVAL=1 quiet bash scripts/scry.sh;
  expect_status 2 || return 1;
  expect_output "differs from the one read before the window" || return 1;
  still_active F1;
}

test_scry_history_never_claims_unfinished_clearance() {
  # The fault record cannot be removed: the history must not say the fault
  # was cleared while it is still on record.
  fixed_f1_lab || return 1;
  local state_mode;
  state_mode="$(stat -c '%a' -- "${module}/state")" || return 1;
  touch -- "${module}/state/fault_history.log";
  chmod 555 -- "${module}/state";
  SCRY_CHECKS=1 quiet bash scripts/scry.sh;
  chmod "${state_mode}" -- "${module}/state";
  expect_status 2 || return 1;
  expect_output "could not be removed" || return 1;
  if grep -q 'cleared F1' -- "${module}/state/fault_history.log"; then
    echo "    the history says F1 was cleared, but F1 is still on record"; return 1;
  fi;
  still_active F1;
}

test_repository_license_and_wording() {
  # The LICENSE is the house text with its one run-in-your-lab permission
  # (sha256 cd7593e3). No
  # published file uses the words the site's style rules exclude, or offers
  # the author's services; the site's own wording check runs on the staged
  # repository as well.
  local digest;
  digest="$(sha256sum -- "${repository_directory}/LICENSE" | cut -d' ' -f1)";
  [ "${digest}" = "cd7593e36ef23cdf229c26faa242c494b5ecc1c5ac19ac4c1a1f34f47a4783d9" ] || { echo "    LICENSE is not the house text with its permission (sha256 ${digest})"; return 1; };
  local hits;
  hits="$(grep -rniE '\bnodes?\b|root[ -]cause|\bh[i]re\b|hir[i]ng|cons[u]lt|paid[ ]work|for[ ]paid|engage[ ]the[ ]author|available[ ]for' -- "${repository_directory}/LICENSE" "${repository_directory}/README.md" "${repository_directory}/module" "${repository_directory}/runbooks")";
  [ -z "${hits}" ] || { echo "    wording the site rules out:"; printf '%s\n' "${hits}" | sed 's/^/    | /'; return 1; };
}

test_repository_public_text() {
  # Public files carry no release identifiers, no paths or words from the
  # private build process, and no full date that falls on a weekday: dates of
  # lab and drafting work are written as months, and example timestamps fall
  # on Saturdays. This file and the mutation list hold the patterns, so they
  # are checked for dates only.
  local hits;
  hits="$(grep -rn -E '\bR0[0-9]{2}\b|claude/|critique_register|adjudicat|reviewer|\bhandoff\b|\bblock [0-9]|kit [Rr]evision' -- "${repository_directory}/LICENSE" "${repository_directory}/README.md" "${repository_directory}/module" "${repository_directory}/runbooks" "${repository_directory}/test" | grep -v -E '/test/(run_all_tests\.sh|mutation_controls\.txt):')";
  [ -z "${hits}" ] || { echo "    private build text in a public file:"; printf '%s\n' "${hits}" | sed 's/^/    | /'; return 1; };
  hits="$(python3 -I -c '
import datetime, os, re, sys
root = sys.argv[1]
for directory, _, names in os.walk(root):
    if "__pycache__" in directory:
        continue
    for name in names:
        if name == "mutation_controls.txt":
            continue
        path = os.path.join(directory, name)
        try:
            text = open(path, encoding="utf-8").read()
        except (UnicodeDecodeError, OSError):
            continue
        if name != "run_all_tests.sh":
            for match in re.finditer(r"\bkit\s+[Rr]evision", text):
                print(os.path.relpath(path, root) + ":" + str(text.count("\n", 0, match.start()) + 1) + ": a kit revision, across a line break or not")
        for number, line in enumerate(text.split("\n"), 1):
            for match in re.finditer(r"\b(20\d\d)-(\d\d)-(\d\d)\b", line):
                try:
                    day = datetime.date(*map(int, match.groups()))
                except ValueError:
                    continue
                if day.weekday() != 5:
                    print(os.path.relpath(path, root) + ":" + str(number) + ": " + match.group(0) + " is a " + day.strftime("%A"))
' "${repository_directory}")";
  [ -z "${hits}" ] || { echo "    weekday dates or a kit revision:"; printf '%s\n' "${hits}" | sed 's/^/    | /'; return 1; };
}

test_runner_reports_nothing_ran() {
  # A test name that matches nothing must not end in success.
  last_output="$(TEST_ONLY=no_such_test bash "${repository_directory}/test/run_all_tests.sh" 2>&1)";
  last_status=$?;
  expect_status 2 || return 1;
  expect_output "NOTHING RAN: no test matched TEST_ONLY=no_such_test";
}

test_mutation_runner_refuses_empty_list() {
  # An empty list of planted defects checks nothing and must say so.
  local empty_list="${test_home}/empty_controls.txt";
  printf '# no controls\n' > "${empty_list}";
  last_output="$(CONTROLS_FILE="${empty_list}" bash "${repository_directory}/test/run_mutation_controls.sh" 2>&1)";
  last_status=$?;
  expect_status 2 || return 1;
  expect_output "NOTHING CHECKED: the control list holds no defects";
}

test_mutation_runner_refuses_unknown_test() {
  # A control naming a test the suite does not define proves nothing, so
  # it is reported as not applied, never as caught.
  local controls="${test_home}/unknown_test_controls.txt";
  printf '%s\t%s\t%s\t%s\t%s\n' M900 module/scripts/fault.sh 'reset_lab() {' 'reset_lab() {' no_such_test > "${controls}" || return 1;
  last_output="$(CONTROLS_FILE="${controls}" bash "${repository_directory}/test/run_mutation_controls.sh" 2>&1)";
  last_status=$?;
  expect_status 1 || return 1;
  expect_output "BROKEN M900: the suite defines no test named no_such_test" || return 1;
  if printf '%s\n' "${last_output}" | grep -q '^caught '; then echo "    an unknown test was counted as a catch"; return 1; fi;
  expect_output "== 0 of 1 defects caught by a named test; 0 missed; 1 did not apply ==";
}

test_mutation_runner_keeps_empty_replacement() {
  # An empty replacement deletes the text. The fields stay in place, so
  # only the named test runs: here it still passes, which is a miss.
  local controls="${test_home}/empty_replacement_controls.txt";
  printf '%s\t%s\t%s\t%s\t%s\n' M901 test/run_mutation_controls.sh '# A test that still passes with the defect in place proves nothing.' '' setup_twice_refused > "${controls}" || return 1;
  local started="${SECONDS}";
  last_output="$(MUTATION_TEST_SECONDS=300 CONTROLS_FILE="${controls}" bash "${repository_directory}/test/run_mutation_controls.sh" 2>&1)";
  last_status=$?;
  expect_status 1 || return 1;
  expect_output "MISSED M901: setup_twice_refused still passes with the defect" || return 1;
  [ $((SECONDS - started)) -lt 120 ] || { echo "    took $((SECONDS - started)) s: more than the named test ran"; return 1; };
}

test_mutation_runner_stops_slow_test() {
  # A test that runs past the limit is stopped and proves nothing.
  local controls="${test_home}/slow_controls.txt";
  printf '%s\t%s\t%s\t%s\t%s\n' M902 test/run_all_tests.sh 'test_setup_twice_refused\x28) {' 'test_setup_twice_refused\x28) {\n  sleep 60;' setup_twice_refused > "${controls}" || return 1;
  local started="${SECONDS}";
  last_output="$(MUTATION_TEST_SECONDS=3 CONTROLS_FILE="${controls}" bash "${repository_directory}/test/run_mutation_controls.sh" 2>&1)";
  last_status=$?;
  expect_status 1 || return 1;
  expect_output "BROKEN M902: setup_twice_refused ran past 3 s and was stopped, so it proves nothing" || return 1;
  [ $((SECONDS - started)) -lt 40 ] || { echo "    took $((SECONDS - started)) s: the limit did not stop the test"; return 1; };
}

test_mutation_runner_counts_exit_2_as_broken() {
  # A copy whose suite checks nothing (exit 2) has not caught anything.
  local controls="${test_home}/exit_2_controls.txt";
  printf '%s\t%s\t%s\t%s\t%s\n' M903 test/run_all_tests.sh 'scratch_root=\x22$\x28mktemp -d -t systemd_fault_lab_tests_XXXXXX)\x22 || exit 2;' 'exit 2;' setup_twice_refused > "${controls}" || return 1;
  last_output="$(CONTROLS_FILE="${controls}" bash "${repository_directory}/test/run_mutation_controls.sh" 2>&1)";
  last_status=$?;
  expect_status 1 || return 1;
  expect_output "BROKEN M903: setup_twice_refused ended with exit 2, not a failed test, so it proves nothing" || return 1;
  if printf '%s\n' "${last_output}" | grep -q '^caught '; then echo "    exit 2 was counted as a catch"; return 1; fi;
}

test_evidence_never_overwrites() {
  setup_lab || return 1;
  quiet bash scripts/evidence.sh same || return 1;
  quiet bash scripts/evidence.sh same || return 1;
  quiet bash scripts/evidence.sh same || return 1;
  local count;
  count="$(find "${module}/evidence" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | wc -l)";
  [ "${count}" = "3" ] || { echo "    expected 3 bundles, found ${count}"; return 1; };
}

test_evidence_rejects_bad_label() {
  setup_lab || return 1;
  quiet bash scripts/evidence.sh "../escape"; expect_status 1 || return 1;
  expect_output "label must be 1 to 32 lowercase letters, digits, or hyphens";
}

test_teardown_leaves_foreign_unit() {
  setup_lab || return 1;
  quiet bash scripts/teardown.sh || return 1;
  # A file with the lab's unit name that the lab did not write. Teardown
  # removed the unit directory if setup created it, so make it again, as a
  # user with units of their own would have it.
  mkdir -p -- "$(unit_dir)";
  printf '[Unit]\nDescription=someone else\n' > "$(unit_dir)/apprentice.service";
  quiet bash scripts/teardown.sh;
  local kept="no";
  [ -e "$(unit_dir)/apprentice.service" ] && kept="yes";
  rm -f -- "$(unit_dir)/apprentice.service";
  expect_status 1 || return 1;
  expect_output "was not written by this lab; left in place" || return 1;
  [ "${kept}" = "yes" ] || { echo "    teardown removed a file it did not write"; return 1; };
}

test_teardown_clears_failed_units() {
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F1 || return 1;
  settle;
  quiet systemctl --user show apprentice.service --property=ActiveState --value;
  [ "${last_output}" = "failed" ] || { echo "    F1 did not leave the unit failed: ${last_output}"; return 1; };
  quiet bash scripts/teardown.sh; expect_status 0 || return 1;
  expect_output "cleared the failed state of apprentice.service" || return 1;
  quiet systemctl --user show apprentice.service --property=ActiveState --value;
  [ "${last_output}" != "failed" ] || { echo "    still failed after teardown"; return 1; };
}

test_teardown_removes_directories_it_created() {
  # Setup records every directory it creates outside the module; teardown
  # removes each one again. In stand-in mode the test's home starts without
  # a user unit directory, so setup must have recorded it.
  setup_lab || return 1;
  local record="${module}/state/created_directories.txt" directory;
  if [ "${mode}" != "real" ]; then
    grep -qxF -- "$(unit_dir)" "${record}" 2>/dev/null || { echo "    setup did not record $(unit_dir)"; return 1; };
  fi;
  local recorded="";
  [ -f "${record}" ] && recorded="$(cat -- "${record}")";
  quiet bash scripts/teardown.sh;
  expect_status 0 || return 1;
  while IFS= read -r directory; do
    [ -n "${directory}" ] || continue;
    if [ -e "${directory}" ]; then
      echo "    ${directory} is still there after teardown"; return 1;
    fi;
  done <<< "${recorded}";
}

test_teardown_leaves_nonempty_created_directory() {
  # A file someone else put in a directory setup created: teardown leaves
  # the directory and the file, says so, and still succeeds.
  setup_lab || return 1;
  if [ "${mode}" != "real" ]; then
    grep -qxF -- "$(unit_dir)" "${module}/state/created_directories.txt" 2>/dev/null || { echo "    setup did not record $(unit_dir)"; return 1; };
  elif ! grep -qxF -- "$(unit_dir)" "${module}/state/created_directories.txt" 2>/dev/null; then
    return 0;
  fi;
  printf '# someone else\n' > "$(unit_dir)/someone-else.service";
  quiet bash scripts/teardown.sh;
  local status="${last_status}";
  local file_kept="no";
  [ -f "$(unit_dir)/someone-else.service" ] && file_kept="yes";
  rm -f -- "$(unit_dir)/someone-else.service";
  [ "${file_kept}" = "yes" ] || { echo "    teardown deleted a file this lab did not write"; return 1; };
  [ "${status}" = "0" ] || { echo "    teardown failed (status ${status})"; return 1; };
  expect_output "left $(unit_dir) in place";
}

test_teardown_twice_clean() {
  setup_lab || return 1;
  quiet bash scripts/teardown.sh; expect_status 0 || return 1;
  expect_output "torn down" || return 1;
  [ ! -e "$(unit_dir)/apprentice.service" ] || { echo "    unit file left"; return 1; };
  quiet bash scripts/teardown.sh; expect_status 0;
}

test_teardown_removes_fault_dropin() {
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F5 || return 1;
  quiet bash scripts/teardown.sh; expect_status 0 || return 1;
  [ ! -e "$(unit_dir)/apprentice.service.d" ] || { echo "    drop-in left"; return 1; };
}

test_teardown_stops_when_it_cannot_check() {
  setup_lab || return 1;
  FAKE_SS_FAIL=1 quiet bash scripts/teardown.sh; expect_status 1 || return 1;
  expect_output "STOP";
}

test_scripts_refuse_root() {
  local fake_bin="${test_home}/fake_root_bin";
  mkdir -p -- "${fake_bin}";
  # The single quotes are deliberate: this writes a script, unexpanded.
  # shellcheck disable=SC2016
  printf '#!/usr/bin/env bash\nif [ "${1:-}" = "-u" ]; then echo 0; else /usr/bin/id "$@"; fi\n' > "${fake_bin}/id";
  chmod +x "${fake_bin}/id";
  local script;
  for script in setup check teardown fault scry evidence; do
    last_output="$(in_lab env PATH="${fake_bin}:${stub_directory}:${PATH}" bash "scripts/${script}.sh" status 2>&1)";
    if ! printf '%s' "${last_output}" | grep -qF "refusing to run as root"; then
      echo "    ${script}.sh did not refuse root";
      printf '%s\n' "${last_output}" | sed 's/^/    | /';
      return 1;
    fi;
  done;
}

# --- runbook pages: run the page's own command lines -------------------------

page_commands() {
  # page_commands FILE: print the page's pasteable command lines, in page
  # order, without their indentation. A command line is an indented line
  # that starts with a known command or assignment and ends in ";".
  grep -E '^ +(\[\[ -o errexit |ready=|module_directory=|fault_time=|fragment_path=|start_time=|SCRY_CHECKS=|diff |systemctl |journalctl |stat |install |chmod |cmp |curl |cat |rm |bash )' -- "${1}" \
    | grep -E ';$' | sed -E 's/^ +//';
}

test_runbook_f1_page() {
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F1.md";
  local lines;
  lines="$(page_commands "${page}")";
  local count;
  count="$(printf '%s\n' "${lines}" | grep -c .)";
  # The errexit check, module_directory, fault_time, E1 to E8, action 1
  # and 2, V1 to V4.
  [ "${count}" = "17" ] || { echo "    expected 17 command lines on the page, found ${count}"; return 1; };
  # T06: every command line parses and ends with a terminator.
  local line;
  while IFS= read -r line; do
    bash -n <<< "${line}" 2>/dev/null || { echo "    does not parse: ${line}"; return 1; };
  done <<< "${lines}";

  # Stage the lab where the page expects it: LAB_HOME/modules/apprentice-lab.
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F1 || return 1;
  settle;

  # Run the page's lines in one shell, in order, marking each.
  local script="${test_home}/page_f1.sh";
  {
    echo 'set -u;';
    local number=0;
    while IFS= read -r line; do
      number=$((number + 1));
      printf 'echo "=== %s";\n%s\n' "${number}" "${line}";
    done <<< "${lines}";
  } > "${script}";
  last_output="$(in_lab env LAB_HOME="${lab_home}" bash "${script}" 2>&1)";
  last_status=$?;

  section() {
    # section N: the output printed after marker N.
    printf '%s\n' "${last_output}" | awk -v n="${1}" '$0 == "=== " n { on = 1; next } /^=== / { on = 0 } on';
  }
  fail_section() {
    echo "    ${1}"; printf '%s\n' "$(section "${2}")" | sed 's/^/    | /'; return 1;
  }
  # Section 3's shell check: the page runs with errexit off.
  [ "$(section 1)" = "errexit off" ] || { fail_section "errexit check" 1; return 1; };
  # The module directory line names the directory, for a new shell.
  [ "$(section 2)" = "module_directory='${lab_home}/modules/apprentice-lab'" ] || { fail_section "module_directory" 2; return 1; };
  # The start is bounded even if systemctl ignores the first signal.
  grep -q 'timeout --kill-after=5 10 systemctl --user start apprentice.service' -- "${page}" || { echo "    the start is not bounded by --kill-after"; return 1; };
  section 3 | grep -Eq '^fault on record since [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8} UTC$' || { fail_section "fault_time" 3; return 1; };
  # E1: diff exit 1, and exactly the two APPRENTICE_MODE lines.
  section 4 | grep -qx 'diff exit 1' || { fail_section "E1 exit" 4; return 1; };
  { [ "$(section 4 | grep -c '^[<>] ')" = "2" ] && section 4 | grep -q '^< APPRENTICE_MODE=' && section 4 | grep -q '^> APPRENTICE_MODE='; } || { fail_section "E1 lines" 4; return 1; };
  { section 5 | grep -qx 'ActiveState=failed' && section 5 | grep -qx 'Result=exit-code' && section 5 | grep -qx 'ExecMainStatus=2'; } || { fail_section "E2" 5; return 1; };
  { section 6 | grep -q 'APPRENTICE_MODE' && section 6 | grep -qx 'journalctl exit 0, grep exit 0'; } || { fail_section "E3" 6; return 1; };
  [ "$(section 7)" = "600" ] || { fail_section "E4" 7; return 1; };
  [ "$(section 8)" = "$(printf 'wellspring-ok\nhttp status 200\ncurl exit 0')" ] || { fail_section "E5" 8; return 1; };
  [ "$(section 9)" = "$(printf 'DropInPaths=\nDropInPaths=')" ] || { fail_section "E6" 9; return 1; };
  [ "$(section 10)" = "$(printf 'FragmentPath=%s\nNeedDaemonReload=no' "$(unit_dir)/apprentice.service")" ] || { fail_section "E7" 10; return 1; };
  [ "$(section 11)" = "systemctl exit 0, grep exit 1" ] || { fail_section "E8" 11; return 1; };
  [ "$(section 12)" = "configuration restored" ] || { fail_section "action 1" 12; return 1; };
  section 13 | grep -Eq "^start requested; start_time='[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}\.[0-9]{6} UTC'$" || { fail_section "action 2" 13; return 1; };
  { section 14 | grep -Eqx 'ready=yes after [0-9]+ check\(s\)' && section 14 | grep -qx 'ActiveState=active'; } || { fail_section "V1" 14; return 1; };
  [ "$(section 15)" = "600" ] || { fail_section "V2" 15; return 1; };
  # The stand-in journal ignores --since, so it also counts setup's line;
  # the real journal must show exactly the one line the page promises.
  { [ "$(section 16 | sed -n 2p)" = "journalctl exit 0, grep exit 0" ] && [ "$(section 16 | wc -l)" = "2" ]; } || { fail_section "V3 statuses" 16; return 1; };
  if [ "${mode}" = "real" ]; then
    [ "$(section 16 | head -n 1)" = "1" ] || { fail_section "V3, expected 1" 16; return 1; };
  else
    [ "$(section 16 | head -n 1)" -ge 1 ] 2>/dev/null || { fail_section "V3" 16; return 1; };
  fi;
  section 17 | head -n 1 | grep -q '5 check(s) 15 s apart$' || { fail_section "V4 window" 17; return 1; };
  section 17 | tail -n 2 | head -n 1 | grep -q '^scry.sh: CLEAR: F1 recovered and verified' || { fail_section "V4 result" 17; return 1; };
  [ "$(section 17 | tail -n 1)" = "scry exit 0" ] || { fail_section "V4 exit status" 17; return 1; };
}

page_run() {
  # page_run PAGE FAULT: stage the lab where pages expect it, inject FAULT,
  # then run every command line of PAGE in one shell, marking each with
  # "=== N". Leaves the output in last_output.
  local page="${repository_directory}/runbooks/${1}";
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject "${2}" || return 1;
  settle;
  local script="${test_home}/page_run.sh" number=0 line;
  {
    echo 'set -u;';
    while IFS= read -r line; do
      number=$((number + 1));
      printf 'echo "=== %s";\n%s\n' "${number}" "${line}";
    done <<< "$(page_commands "${page}")";
  } > "${script}";
  page_line_count="${number}";
  last_output="$(in_lab env LAB_HOME="${lab_home}" bash "${script}" 2>&1)";
  last_status=$?;
}

page_section() {
  # page_section N: the output printed after marker N of the last page_run.
  printf '%s\n' "${last_output}" | awk -v n="${1}" '$0 == "=== " n { on = 1; next } /^=== / { on = 0 } on';
}

page_fail() {
  echo "    ${1}"; page_section "${2}" | sed 's/^/    | /'; return 1;
}

test_runbook_f2_page() {
  page_run RB-APPRENTICE-F2.md F2 || return 1;
  local lab_home="${test_home}/labhome";
  [ "${page_line_count}" = "17" ] || { echo "    expected 17 command lines, found ${page_line_count}"; return 1; };
  [ "$(page_section 1)" = "errexit off" ] || { page_fail "errexit check" 1; return 1; };
  [ "$(page_section 2)" = "module_directory='${lab_home}/modules/apprentice-lab'" ] || { page_fail "module_directory" 2; return 1; };
  page_section 3 | grep -Eq '^fault on record since ' || { page_fail "fault_time" 3; return 1; };
  # E1: the configuration cannot be read, which section 5 lists as a finding.
  [ "$(page_section 4)" = "$(printf 'diff: %s/modules/apprentice-lab/configuration/apprentice.environment: Permission denied\ndiff exit 2' "${lab_home}")" ] || { page_fail "E1" 4; return 1; };
  { page_section 5 | grep -qx 'ActiveState=failed' && page_section 5 | grep -qx 'Result=exit-code' && page_section 5 | grep -qx 'ExecMainStatus=3'; } || { page_fail "E2" 5; return 1; };
  { page_section 6 | grep -q 'configuration file not readable (permission denied)' && page_section 6 | grep -qx 'journalctl exit 0, grep exit 0'; } || { page_fail "E3" 6; return 1; };
  [ "$(page_section 7)" = "200" ] || { page_fail "E4" 7; return 1; };
  [ "$(page_section 8)" = "$(printf 'wellspring-ok\nhttp status 200\ncurl exit 0')" ] || { page_fail "E5" 8; return 1; };
  [ "$(page_section 9)" = "$(printf 'DropInPaths=\nDropInPaths=')" ] || { page_fail "E6" 9; return 1; };
  [ "$(page_section 10)" = "$(printf 'FragmentPath=%s\nNeedDaemonReload=no' "$(unit_dir)/apprentice.service")" ] || { page_fail "E7" 10; return 1; };
  [ "$(page_section 11)" = "systemctl exit 0, grep exit 1" ] || { page_fail "E8" 11; return 1; };
  [ "$(page_section 12)" = "$(printf '600\nmode restored; contents match the baseline')" ] || { page_fail "action 1" 12; return 1; };
  page_section 13 | grep -Eq "^start requested; start_time='[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}\.[0-9]{6} UTC'$" || { page_fail "action 2" 13; return 1; };
  { page_section 14 | grep -Eqx 'ready=yes after [0-9]+ check\(s\)' && page_section 14 | grep -qx 'ActiveState=active'; } || { page_fail "V1" 14; return 1; };
  [ "$(page_section 15)" = "600" ] || { page_fail "V2" 15; return 1; };
  [ "$(page_section 16 | sed -n 2p)" = "journalctl exit 0, grep exit 0" ] || { page_fail "V3 statuses" 16; return 1; };
  if [ "${mode}" = "real" ]; then
    [ "$(page_section 16 | head -n 1)" = "1" ] || { page_fail "V3, expected 1" 16; return 1; };
  fi;
  page_section 17 | head -n 1 | grep -q '5 check(s) 15 s apart$' || { page_fail "V4 window" 17; return 1; };
  page_section 17 | tail -n 2 | head -n 1 | grep -q '^scry.sh: CLEAR: F2 recovered and verified' || { page_fail "V4 result" 17; return 1; };
  [ "$(page_section 17 | tail -n 1)" = "scry exit 0" ] || { page_fail "V4 exit status" 17; return 1; };
}

test_runbook_f2_action_stops_when_contents_differ() {
  # Mode 200 still lets the owner write, so the contents can change while
  # E1 cannot see them. Step 1 must refuse to call that restored.
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F2 || return 1;
  printf 'APPRENTICE_EXTRA=1\n' >> "${module}/configuration/apprentice.environment";
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F2.md";
  last_output="$(in_lab env LAB_HOME="${lab_home}" bash -c "$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 1)
$(page_commands "${page}" | grep -F 'chmod 600')" 2>&1)";
  # An appended line makes the baseline a prefix, so cmp says "EOF on",
  # not "differ"; either cmp line is the stop the page names.
  expect_output "cmp: " || return 1;
  if printf '%s' "${last_output}" | grep -q 'mode restored'; then
    echo "    called the file restored although its contents differ"; return 1;
  fi;
}

page_expect_common_evidence() {
  # Lines 1 and 2 and the evidence checks every fault page shares, for the
  # results that do not change between F3, F4, and F5. $1 is the E5 result
  # this fault expects.
  local lab_home="${test_home}/labhome";
  [ "$(page_section 1)" = "errexit off" ] || { page_fail "errexit check" 1; return 1; };
  [ "$(page_section 2)" = "module_directory='${lab_home}/modules/apprentice-lab'" ] || { page_fail "module_directory" 2; return 1; };
  page_section 3 | grep -Eq '^fault on record since ' || { page_fail "fault_time" 3; return 1; };
  [ "$(page_section 4)" = "diff exit 0" ] || { page_fail "E1" 4; return 1; };
  [ "$(page_section 6)" = "journalctl exit 0, grep exit 1" ] || { page_fail "E3" 6; return 1; };
  [ "$(page_section 7)" = "600" ] || { page_fail "E4" 7; return 1; };
  [ "$(page_section 11)" = "systemctl exit 0, grep exit 1" ] || { page_fail "E8" 11; return 1; };
}

page_expect_v3() {
  # $1 is the marker number of V3.
  { [ "$(page_section "${1}" | sed -n 2p)" = "journalctl exit 0, grep exit 0" ] && [ "$(page_section "${1}" | wc -l)" = "2" ]; } || { page_fail "V3 statuses" "${1}"; return 1; };
  if [ "${mode}" = "real" ]; then
    [ "$(page_section "${1}" | head -n 1)" = "1" ] || { page_fail "V3, expected 1" "${1}"; return 1; };
  fi;
}

page_expect_clear() {
  # $1 marker number of V4, $2 fault.
  page_section "${1}" | head -n 1 | grep -q '5 check(s) 15 s apart$' || { page_fail "V4 window" "${1}"; return 1; };
  page_section "${1}" | tail -n 2 | head -n 1 | grep -q "^scry.sh: CLEAR: ${2} recovered and verified" || { page_fail "V4 result" "${1}"; return 1; };
  [ "$(page_section "${1}" | tail -n 1)" = "scry exit 0" ] || { page_fail "V4 exit status" "${1}"; return 1; };
}

page_expect_start() {
  # $1 marker number, $2 the requested verb.
  page_section "${1}" | grep -Eq "^${2} requested; start_time='[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9:]{8}\.[0-9]{6} UTC'$" || { page_fail "${2} request" "${1}"; return 1; };
}

test_runbook_f3_page() {
  page_run RB-APPRENTICE-F3.md F3 || return 1;
  [ "${page_line_count}" = "18" ] || { echo "    expected 18 command lines, found ${page_line_count}"; return 1; };
  page_expect_common_evidence || return 1;
  { page_section 5 | grep -qx 'ActiveState=failed' && page_section 5 | grep -qx 'Result=exit-code' && page_section 5 | grep -qx 'ExecMainStatus=203'; } || { page_fail "E2" 5; return 1; };
  [ "$(page_section 8)" = "$(printf 'wellspring-ok\nhttp status 200\ncurl exit 0')" ] || { page_fail "E5" 8; return 1; };
  [ "$(page_section 9)" = "$(printf 'DropInPaths=\nDropInPaths=')" ] || { page_fail "E6" 9; return 1; };
  { [ "$(page_section 10 | head -n 1)" = "FragmentPath=$(unit_dir)/apprentice.service" ] && page_section 10 | sed -n 2p | grep -Eq ' differ: |cmp: EOF on ' && [ "$(page_section 10 | wc -l)" = "2" ]; } || { page_fail "E7" 10; return 1; };
  [ "$(page_section 12)" = "unit file restored" ] || { page_fail "action 1" 12; return 1; };
  [ "$(page_section 13)" = "NeedDaemonReload=no" ] || { page_fail "action 2" 13; return 1; };
  page_expect_start 14 start || return 1;
  { page_section 15 | grep -Eqx 'ready=yes after [0-9]+ check\(s\)' && page_section 15 | grep -qx 'ActiveState=active'; } || { page_fail "V1" 15; return 1; };
  [ "$(page_section 16)" = "NeedDaemonReload=no" ] || { page_fail "V2" 16; return 1; };
  page_expect_v3 17 || return 1;
  page_expect_clear 18 F3;
}

test_runbook_f3_v2_catches_skipped_reload() {
  # The unit file is restored but systemd was never told: V2 must not pass.
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F3 || return 1;
  cp -- "${module}/state/baseline/apprentice.service" "$(unit_dir)/apprentice.service";
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F3.md";
  last_output="$(in_lab env LAB_HOME="${lab_home}" bash -c "$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 1)
$(page_commands "${page}" | grep -F '&& systemctl --user show apprentice.service --property=NeedDaemonReload;' | tail -n 1)" 2>&1)";
  expect_output "NeedDaemonReload=yes";
}

test_runbook_f4_page() {
  page_run RB-APPRENTICE-F4.md F4 || return 1;
  [ "${page_line_count}" = "17" ] || { echo "    expected 17 command lines, found ${page_line_count}"; return 1; };
  page_expect_common_evidence || return 1;
  { page_section 5 | grep -qx 'ActiveState=active' && page_section 5 | grep -qx 'ExecMainStatus=0'; } || { page_fail "E2" 5; return 1; };
  { page_section 8 | head -n 1 | grep -q '^curl: (7) ' && [ "$(page_section 8 | tail -n 2)" = "$(printf 'http status 000\ncurl exit 7')" ]; } || { page_fail "E5" 8; return 1; };
  [ "$(page_section 9)" = "$(printf 'DropInPaths=\nDropInPaths=')" ] || { page_fail "E6" 9; return 1; };
  [ "$(page_section 10)" = "$(printf 'FragmentPath=%s\nNeedDaemonReload=no' "$(unit_dir)/apprentice.service")" ] || { page_fail "E7" 10; return 1; };
  { page_section 12 | grep -qx 'ActiveState=inactive' && page_section 12 | grep -qx 'SubState=dead' && page_section 12 | grep -qx 'Result=success' && [ "$(page_section 12 | tail -n 1)" = "wellspring unit file matches the baseline" ]; } || { page_fail "action 1" 12; return 1; };
  page_expect_start 13 start || return 1;
  { page_section 14 | grep -Eqx 'ready=yes after [0-9]+ check\(s\)' && page_section 14 | grep -qx 'ActiveState=active'; } || { page_fail "V1" 14; return 1; };
  [ "$(page_section 15)" = "$(printf 'apprentice-ok\nhttp status 200\ncurl exit 0')" ] || { page_fail "V2" 15; return 1; };
  page_expect_v3 16 || return 1;
  page_expect_clear 17 F4;
}

test_runbook_f4_guard_catches_changed_wellspring_unit() {
  # A wellspring that was stopped and also had its unit file changed is not
  # this page's fault: step 1 must not report the unit file as the lab's.
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F4 || return 1;
  printf '# changed\n' >> "$(unit_dir)/wellspring.service";
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F4.md";
  last_output="$(in_lab env LAB_HOME="${lab_home}" bash -c "$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 1)
$(page_commands "${page}" | grep -F 'wellspring unit file matches the baseline')" 2>&1)";
  expect_output "cmp: " || return 1;
  if printf '%s' "${last_output}" | grep -q 'matches the baseline'; then
    echo "    reported a changed unit file as matching"; return 1;
  fi;
}

test_runbook_f5_page() {
  page_run RB-APPRENTICE-F5.md F5 || return 1;
  [ "${page_line_count}" = "19" ] || { echo "    expected 19 command lines, found ${page_line_count}"; return 1; };
  page_expect_common_evidence || return 1;
  { page_section 5 | grep -qx 'ActiveState=active' && page_section 5 | grep -qx 'ExecMainStatus=0'; } || { page_fail "E2" 5; return 1; };
  [ "$(page_section 8)" = "$(printf 'wellspring-ok\nhttp status 200\ncurl exit 0')" ] || { page_fail "E5" 8; return 1; };
  [ "$(page_section 9)" = "$(printf 'DropInPaths=%s\nDropInPaths=\ndrop-in directory present: %s' "$(unit_dir)/apprentice.service.d/50-lab-override.conf" "$(unit_dir)/apprentice.service.d")" ] || { page_fail "E6" 9; return 1; };
  [ "$(page_section 10)" = "$(printf 'FragmentPath=%s\nNeedDaemonReload=no' "$(unit_dir)/apprentice.service")" ] || { page_fail "E7" 10; return 1; };
  [ "$(page_section 12)" = "$(printf '# Created by systemd-fault-lab; scripts/teardown.sh removes it.\n[Service]\nEnvironment=APPRENTICE_PORT=8779')" ] || { page_fail "action 1" 12; return 1; };
  [ "$(page_section 13)" = "drop-in removed" ] || { page_fail "action 2" 13; return 1; };
  [ "$(page_section 14)" = "$(printf 'DropInPaths=\nNeedDaemonReload=no')" ] || { page_fail "action 3" 14; return 1; };
  page_expect_start 15 restart || return 1;
  { page_section 16 | grep -Eqx 'ready=yes after [0-9]+ check\(s\)' && page_section 16 | grep -qx 'ActiveState=active'; } || { page_fail "V1" 16; return 1; };
  [ "$(page_section 17)" = "DropInPaths=" ] || { page_fail "V2" 17; return 1; };
  page_expect_v3 18 || return 1;
  page_expect_clear 19 F5;
}

test_runbook_f5_remove_stops_on_foreign_file() {
  # Another file in the drop-in directory: step 2 must stop, not sweep it.
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F5 || return 1;
  printf '[Service]\n' > "$(unit_dir)/apprentice.service.d/90-someone-else.conf";
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F5.md";
  last_output="$(in_lab env LAB_HOME="${lab_home}" bash -c "$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 1)
$(page_commands "${page}" | grep -F 'echo "drop-in removed"')" 2>&1)";
  rm -f -- "$(unit_dir)/apprentice.service.d/90-someone-else.conf";
  expect_output "rmdir: " || return 1;
  if printf '%s' "${last_output}" | grep -q 'drop-in removed'; then
    echo "    reported the drop-in removed although the directory held another file"; return 1;
  fi;
}

test_runbook_evidence_sections_identical() {
  # Section 4 is the shared evidence set: word for word the same on every
  # RB-APPRENTICE page.
  local first="" page digest;
  for page in "${repository_directory}"/runbooks/RB-APPRENTICE-F*.md; do
    digest="$(sed -n '/^4\. Evidence/,/^5\. Decision/p' -- "${page}" | sha256sum | cut -d' ' -f1)";
    if [ -z "${first}" ]; then
      first="${digest}";
    elif [ "${digest}" != "${first}" ]; then
      echo "    section 4 of $(basename -- "${page}") differs from the first page's";
      return 1;
    fi;
  done;
  [ -n "${first}" ] || { echo "    no runbook pages found"; return 1; };
}

test_runbook_pages_follow_template() {
  # Every page keeps the runbook template's fixed lines: the status form,
  # section 4's heading and rule, a Prints line for every check, the stop
  # line, the stop sentence in section 6, section 8's closing rule, and the
  # handover that lists each action tried.
  # Line breaks are folded to spaces first, so rewrapping a paragraph
  # never fails the check.
  local page missing fixed folded;
  for page in "${repository_directory}"/runbooks/RB-APPRENTICE-F*.md; do
    missing="";
    folded="$(tr '\n' ' ' < "${page}" | sed -E 's/ +/ /g')";
    while IFS= read -r fixed; do
      printf '%s' "${folded}" | grep -qF -- "${fixed}" || missing="${missing} [${fixed}]";
    done <<'FIXED'
; last tested by someone
4. Evidence (read-only; run all of it before deciding, unless a stop applies)
it always prints, every other line it printed is one its text
missing line included: Branch C.
The checks below show the known cause this page fixes is present.
[[ -o errexit ]] && echo "errexit on" || echo "errexit off";
Stop at any point if
Run only the undo section 7 gives for that
A pass or a pending result counts only for a check that ran without
the undo section 7 gives for that failure, make no second attempt, and
each action tried and when in UTC
FIXED
    [ "$(grep -c '^    Prints: ' -- "${page}")" -ge 14 ] || missing="${missing} [a Prints line for each of the 14 checks]";
    [ "$(grep -c '^    Limit: ' -- "${page}")" = "4" ] || missing="${missing} [a Limit line for V1 to V4]";
    if [ -n "${missing}" ]; then
      echo "    $(basename -- "${page}") lacks:${missing}";
      return 1;
    fi;
  done;
}

page_staged_lab() {
  # page_staged_lab: setup, link the lab where the page expects it, inject F1.
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F1 || return 1;
  settle;
}

page_line() {
  # page_line PREFIX: run the one page command line starting with PREFIX
  # (after module_directory and fault_time), keeping its output.
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F1.md";
  local wanted;
  wanted="$(page_commands "${page}" | grep -F -- "${1}" | head -n 1)";
  local preamble;
  preamble="$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 2)";
  last_output="$(in_lab env LAB_HOME="${test_home}/labhome" bash -c "${preamble}
${wanted}" 2>&1)";
  last_status=$?;
}

test_runbook_f1_e7_catches_changed_unit() {
  # The unit file differs from its baseline: an F3 shape
  # that the six-check page revision 2 sent to Branch A.
  page_staged_lab || return 1;
  printf 'Environment=APPRENTICE_PORT=8779\n' >> "$(unit_dir)/apprentice.service";
  page_line 'NeedDaemonReload';
  # cmp reports the difference, so the NeedDaemonReload line never runs.
  expect_output "cmp: " || return 1;
  if printf '%s' "${last_output}" | grep -q 'NeedDaemonReload'; then
    echo "    E7 went on past a unit that differs"; return 1;
  fi;
}

test_runbook_f1_e7_catches_unreloaded_unit() {
  page_staged_lab || return 1;
  cp -- "$(unit_dir)/apprentice.service" "${test_home}/unit_copy";
  printf '# edited, not reloaded\n' >> "$(unit_dir)/apprentice.service";
  cp -- "$(unit_dir)/apprentice.service" "${module}/state/baseline/apprentice.service";
  page_line 'NeedDaemonReload';
  cp -- "${test_home}/unit_copy" "$(unit_dir)/apprentice.service";
  expect_output "NeedDaemonReload=yes";
}

test_runbook_f1_e6_catches_empty_dropin_directory() {
  page_staged_lab || return 1;
  mkdir -p -- "$(unit_dir)/apprentice.service.d";
  page_line 'DropInPaths';
  rmdir -- "$(unit_dir)/apprentice.service.d";
  expect_output "drop-in directory present";
}

test_runbook_f1_e6_catches_wellspring_runtime_dropin() {
  # E6 covers both units and the runtime directory: a drop-in directory for
  # the wellspring under the runtime directory is named, not passed.
  page_staged_lab || return 1;
  local runtime_base;
  # shellcheck disable=SC2016 # expanded by the inner shell, inside the lab
  runtime_base="$(in_lab bash -c 'printf "%s" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}"')/systemd/user";
  mkdir -p -- "${runtime_base}/wellspring.service.d";
  page_line 'DropInPaths';
  rmdir -- "${runtime_base}/wellspring.service.d";
  expect_output "drop-in directory present: ${runtime_base}/wellspring.service.d";
}

test_runbook_f1_e1_reports_diff_error() {
  page_staged_lab || return 1;
  mv -- "${module}/state/baseline/apprentice.environment" "${test_home}/baseline_aside";
  page_line 'diff exit';
  mv -- "${test_home}/baseline_aside" "${module}/state/baseline/apprentice.environment";
  expect_output "diff exit 2";
}

test_runbook_f1_fault_time_empty_prints_nothing() {
  page_staged_lab || return 1;
  mv -- "${module}/state/active_fault" "${test_home}/fault_aside";
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F1.md";
  last_output="$(in_lab env LAB_HOME="${test_home}/labhome" bash -c "$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 2)" 2>&1)";
  mv -- "${test_home}/fault_aside" "${module}/state/active_fault";
  if printf '%s' "${last_output}" | grep -q 'fault on record since'; then
    echo "    printed a fault time with no fault on record"; return 1;
  fi;
}

test_runbook_f1_e8_catches_manager_environment() {
  # APPRENTICE_PORT in the user manager's environment overrides the configuration
  # file, and no drop-in or unit file shows it.
  page_staged_lab || return 1;
  quiet systemctl --user set-environment APPRENTICE_PORT=8779 || return 1;
  page_line "grep '^APPRENTICE_'";
  local seen="${last_output}";
  quiet systemctl --user unset-environment APPRENTICE_PORT;
  last_output="${seen}";
  expect_output "APPRENTICE_PORT=8779" || return 1;
  expect_output "systemctl exit 0, grep exit 0";
}

test_runbook_f1_e1_reports_unreadable_configuration() {
  # A fault F2 lab: the configuration cannot be read, so E1 cannot compare. The
  # page lists that line as a finding (see RB-APPRENTICE-F2), not an error.
  local lab_home="${test_home}/labhome";
  mkdir -p -- "${lab_home}/modules";
  ln -s -- "${module}" "${lab_home}/modules/apprentice-lab";
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F2 || return 1;
  settle;
  page_line 'diff exit';
  expect_output "diff: ${lab_home}/modules/apprentice-lab/configuration/apprentice.environment: Permission denied" || return 1;
  expect_output "diff exit 2";
}

test_runbook_f1_e5_catches_http_error() {
  # Round 2: a reply with the right body and HTTP status 503 still exits
  # curl 0, so E5 must print the HTTP status.
  page_staged_lab || return 1;
  quiet systemctl --user stop wellspring.service || return 1;
  settle;
  python3 -I -c '
import http.server
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        d = b"wellspring-ok\n"
        self.send_response(503); self.send_header("Content-Length", str(len(d))); self.end_headers(); self.wfile.write(d)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", 8771), H).handle_request()' &
  local server=$!;
  sleep 1;
  page_line 'http status';
  kill "${server}" 2>/dev/null; wait "${server}" 2>/dev/null;
  expect_output "wellspring-ok" || return 1;
  expect_output "http status 503";
}

test_runbook_f1_e7_catches_unexpected_path() {
  # Round 2: the loaded unit file has the baseline's bytes but is not the
  # file this lab writes. Here the reader's shell names another configuration
  # directory than the one the unit was loaded from.
  page_staged_lab || return 1;
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F1.md";
  last_output="$(in_lab env LAB_HOME="${test_home}/labhome" XDG_CONFIG_HOME="${test_home}/other-configuration" bash -c "$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 2)
$(page_commands "${page}" | grep -F 'fragment_path=')" 2>&1)";
  # Only the path line is asserted: the stand-in works out NeedDaemonReload
  # from the caller's environment, a real manager from its own.
  expect_output "FragmentPath=$(unit_dir)/apprentice.service" || return 1;
  expect_output "not the file this lab writes";
}

test_runbook_f1_module_directory_missing_prints_nothing() {
  # Round 2: a LAB_HOME lost in a new shell points the page at a module
  # that is not there; the first line must print nothing.
  page_staged_lab || return 1;
  local page="${repository_directory}/runbooks/RB-APPRENTICE-F1.md";
  last_output="$(in_lab env LAB_HOME="${test_home}/no-such-lab" bash -c "$(page_commands "${page}" | sed '/^\[\[ -o errexit /d' | head -n 1)" 2>&1)";
  if [ -n "${last_output}" ]; then
    echo "    printed something for a module that is not there:"; printf '%s\n' "${last_output}" | sed 's/^/    | /'; return 1;
  fi;
}

plant_directory_after_mkdir() {
  # plant_directory_after_mkdir SUFFIX NAME: put a mkdir on PATH that runs
  # the real one, then makes NAME a directory inside each directory it made
  # whose path ends in SUFFIX, so a later write to that file name fails.
  local wrapper="${test_home}/mkdir_wrapper";
  local real_mkdir;
  real_mkdir="$(command -v mkdir)" || { echo "    mkdir not found"; return 1; };
  "${real_mkdir}" -p -- "${wrapper}";
  # shellcheck disable=SC2016 # the wrapper's own variables expand when it runs, not here
  printf '#!/usr/bin/env bash\n"%s" "$@" || exit $?\nfor argument in "$@"; do\n  case "${argument}" in\n    -*) ;;\n    *"%s") "%s" -p -- "${argument}/%s" ;;\n  esac;\ndone;\nexit 0\n' "${real_mkdir}" "${1}" "${real_mkdir}" "${2}" > "${wrapper}/mkdir";
  chmod 755 -- "${wrapper}/mkdir";
  echo "${wrapper}";
}

test_evidence_reports_unwritten_file() {
  # A file the capture could not write leaves the bundle incomplete: that
  # is exit 1 with the file named, never "evidence written".
  setup_lab || return 1;
  local wrapper;
  wrapper="$(plant_directory_after_mkdir "-unwritable" health.txt)" || return 1;
  PATH="${wrapper}:${PATH}" quiet bash scripts/evidence.sh unwritable;
  expect_status 1 || return 1;
  expect_output "could not write" || return 1;
  expect_output "health.txt" || return 1;
  expect_output "STOP: evidence incomplete: 1 file(s)" || return 1;
  if printf '%s' "${last_output}" | grep -qF "evidence written to"; then
    echo "    claimed the evidence was written";
    return 1;
  fi;
}

test_setup_refuses_filesystem_ignoring_mode() {
  # On a file system that does not keep file modes, the baseline would
  # record the wrong mode and F2 could never happen. Setup refuses before
  # any unit file is written.
  local wrapper="${test_home}/stat_wrapper";
  local real_stat;
  real_stat="$(command -v stat)" || { echo "    stat not found"; return 1; };
  mkdir -p -- "${wrapper}";
  # shellcheck disable=SC2016 # the wrapper's own variables expand when it runs, not here
  printf '#!/usr/bin/env bash\nif [ "${1:-}" = "-c" ] && [ "${2:-}" = "%%a" ]; then echo 777; exit 0; fi\nexec "%s" "$@"\n' "${real_stat}" > "${wrapper}/stat";
  chmod 755 -- "${wrapper}/stat";
  PATH="${wrapper}:${PATH}" quiet bash scripts/setup.sh;
  expect_status 1 || return 1;
  expect_output "this file system does not keep file modes (asked for 600, got 777)" || return 1;
  [ ! -e "${module}/configuration/apprentice.environment" ] || { echo "    configuration left in place"; return 1; };
  [ ! -e "$(unit_dir)/apprentice.service" ] || { echo "    unit file written despite the refusal"; return 1; };
}

test_setup_refuses_failed_health_transfer() {
  # curl printed the healthy answer but reported the transfer failed (exit
  # 18): setup does not take that as healthy, and records no baseline.
  local wrapper="${test_home}/curl_cut_short";
  local real_curl;
  real_curl="$(command -v curl)" || { echo "    curl not found"; return 1; };
  mkdir -p -- "${wrapper}";
  printf '#!/usr/bin/env bash\n"%s" "$@"\nexit 18\n' "${real_curl}" > "${wrapper}/curl";
  chmod 755 -- "${wrapper}/curl";
  PATH="${wrapper}:${PATH}" quiet bash scripts/setup.sh;
  expect_status 1 || return 1;
  expect_output "(curl exit 18)" || return 1;
  [ ! -e "${module}/state/baseline/baseline.txt" ] || { echo "    baseline recorded anyway"; return 1; };
}

test_setup_refuses_unwritten_baseline() {
  # The baseline file could not be written: setup says so and fails,
  # never "baseline recorded".
  local wrapper;
  wrapper="$(plant_directory_after_mkdir "/state/baseline" baseline.txt)" || return 1;
  PATH="${wrapper}:${PATH}" quiet bash scripts/setup.sh;
  expect_status 1 || return 1;
  expect_output "could not write" || return 1;
  if printf '%s' "${last_output}" | grep -qF "baseline recorded"; then
    echo "    claimed the baseline was recorded";
    return 1;
  fi;
}

test_teardown_leaves_foreign_running_unit() {
  # A running unit with the lab's name that this lab did not write is the
  # user's own: teardown does not stop it, and says so.
  mkdir -p -- "$(unit_dir)";
  printf '[Unit]\nDescription=someone else\n\n[Service]\nExecStart=/usr/bin/sleep 300\n' > "$(unit_dir)/apprentice.service";
  quiet systemctl --user daemon-reload;
  quiet systemctl --user start apprentice.service;
  settle;
  quiet bash scripts/teardown.sh;
  local teardown_status="${last_status}";
  local teardown_output="${last_output}";
  local state;
  state="$(in_lab systemctl --user show apprentice.service --property=ActiveState --value 2>/dev/null)";
  quiet systemctl --user stop apprentice.service;
  rm -f -- "$(unit_dir)/apprentice.service";
  quiet systemctl --user daemon-reload;
  last_output="${teardown_output}";
  [ "${teardown_status}" = "1" ] || { echo "    teardown exited ${teardown_status}, expected 1"; return 1; };
  expect_output "STOP: apprentice.service is loaded from $(unit_dir)/apprentice.service, which is gone or does not carry this lab's marker; not stopped. If it is yours, stop it yourself: systemctl --user stop apprentice.service" || return 1;
  if printf '%s' "${teardown_output}" | grep -qF "stopped apprentice.service"; then
    echo "    teardown stopped a unit it did not write";
    return 1;
  fi;
  [ "${state}" = "active" ] || { echo "    the foreign unit was ${state:-unknown} after teardown, expected active"; return 1; };
}

test_teardown_leaves_running_unit_whose_file_is_gone() {
  # The lab's unit file was removed while its unit runs: nothing shows this
  # lab wrote what is running, so teardown leaves it and says so.
  setup_lab || return 1;
  rm -f -- "$(unit_dir)/apprentice.service";
  quiet bash scripts/teardown.sh;
  local teardown_status="${last_status}";
  local teardown_output="${last_output}";
  local state;
  state="$(in_lab systemctl --user show apprentice.service --property=ActiveState --value 2>/dev/null)";
  quiet systemctl --user stop apprentice.service;
  quiet systemctl --user daemon-reload;
  last_output="${teardown_output}";
  [ "${teardown_status}" = "1" ] || { echo "    teardown exited ${teardown_status}, expected 1"; return 1; };
  expect_output "STOP: apprentice.service is loaded from $(unit_dir)/apprentice.service, which is gone or does not carry this lab's marker; not stopped. If it is yours, stop it yourself: systemctl --user stop apprentice.service" || return 1;
  if printf '%s' "${teardown_output}" | grep -qF "stopped apprentice.service"; then
    echo "    teardown stopped a unit whose file it could not check";
    return 1;
  fi;
  [ "${state}" = "active" ] || { echo "    the unit was ${state:-unknown} after teardown, expected active"; return 1; };
}

test_teardown_leaves_unit_loaded_from_elsewhere() {
  # The manager reports both units loaded from another directory than this
  # lab's: those units are the user's, so teardown leaves them running and
  # names each one, with its own path, in its own STOP line.
  setup_lab || return 1;
  local wrapper="${test_home}/systemctl_elsewhere";
  local real_systemctl;
  real_systemctl="$(in_lab command -v systemctl)" || { echo "    systemctl not found"; return 1; };
  local lab_path;
  lab_path="$(in_lab printenv PATH)" || return 1;
  local lab_home;
  lab_home="$(in_lab printenv HOME)" || return 1;
  local other="${lab_home}/.local/share/systemd/user";
  mkdir -p -- "${wrapper}";
  # shellcheck disable=SC2016  # the wrapper's own variables expand when it runs
  printf '#!/usr/bin/env bash\ncase "${*}" in\n  "--user show apprentice.service --property=FragmentPath") echo "FragmentPath=%s/apprentice.service"; exit 0 ;;\n  "--user show wellspring.service --property=FragmentPath") echo "FragmentPath=%s/wellspring.service"; exit 0 ;;\nesac;\nexec "%s" "$@"\n' "${other}" "${other}" "${real_systemctl}" > "${wrapper}/systemctl";
  chmod 755 -- "${wrapper}/systemctl";
  quiet env PATH="${wrapper}:${lab_path}" bash scripts/teardown.sh;
  local teardown_status="${last_status}";
  local teardown_output="${last_output}";
  local apprentice_state;
  local wellspring_state;
  apprentice_state="$(in_lab systemctl --user show apprentice.service --property=ActiveState --value 2>/dev/null)";
  wellspring_state="$(in_lab systemctl --user show wellspring.service --property=ActiveState --value 2>/dev/null)";
  # Teardown left both units running and removed their unit files, so the
  # lab's own cleanup no longer sees them; stop them here, and fail if that
  # cleanup fails, so no later test inherits a listener.
  local cleanup_failed="";
  quiet systemctl --user stop apprentice.service wellspring.service || cleanup_failed="stop";
  quiet systemctl --user daemon-reload || cleanup_failed="${cleanup_failed:+${cleanup_failed} and }daemon-reload";
  [ -z "${cleanup_failed}" ] || { echo "    cleanup failed: ${cleanup_failed}"; printf '%s\n' "${last_output}" | sed 's/^/    | /'; return 1; };
  last_output="${teardown_output}";
  [ "${teardown_status}" = "1" ] || { echo "    teardown exited ${teardown_status}, expected 1"; return 1; };
  local unit;
  for unit in apprentice.service wellspring.service; do
    if ! printf '%s\n' "${teardown_output}" | grep -qxF -- "teardown.sh: STOP: ${unit} is loaded from ${other}/${unit}, not from this lab's unit file; not stopped. If it is yours, stop it yourself: systemctl --user stop ${unit}"; then
      echo "    no STOP line naming ${unit}, ${other}/${unit}, and how to stop it";
      printf '%s\n' "${teardown_output}" | sed 's/^/    | /';
      return 1;
    fi;
  done;
  [ "${apprentice_state}" = "active" ] || { echo "    the apprentice was ${apprentice_state:-unknown} after teardown, expected active"; return 1; };
  [ "${wellspring_state}" = "active" ] || { echo "    the wellspring was ${wellspring_state:-unknown} after teardown, expected active"; return 1; };
}

test_teardown_names_stopped_unit_loaded_from_elsewhere() {
  # Once the user has stopped a unit teardown reported as loaded from
  # elsewhere, teardown names and skips it and exits 0, so close can follow.
  setup_lab || return 1;
  local wrapper="${test_home}/systemctl_elsewhere";
  local real_systemctl;
  real_systemctl="$(in_lab command -v systemctl)" || { echo "    systemctl not found"; return 1; };
  local lab_path;
  lab_path="$(in_lab printenv PATH)" || return 1;
  local lab_home;
  lab_home="$(in_lab printenv HOME)" || return 1;
  local other="${lab_home}/.local/share/systemd/user";
  mkdir -p -- "${wrapper}";
  # shellcheck disable=SC2016  # the wrapper's own variables expand when it runs
  printf '#!/usr/bin/env bash\nif [ "${*}" = "--user show apprentice.service --property=FragmentPath" ]; then echo "FragmentPath=%s/apprentice.service"; exit 0; fi;\nexec "%s" "$@"\n' "${other}" "${real_systemctl}" > "${wrapper}/systemctl";
  chmod 755 -- "${wrapper}/systemctl";
  quiet systemctl --user stop apprentice.service || return 1;
  quiet env PATH="${wrapper}:${lab_path}" bash scripts/teardown.sh;
  expect_status 0 || return 1;
  if ! printf '%s\n' "${last_output}" | grep -qxF -- "teardown.sh: left apprentice.service: it is loaded from ${other}/apprentice.service, not from this lab's unit file, and is not running"; then
    echo "    no line naming the stopped apprentice and ${other}/apprentice.service";
    printf '%s\n' "${last_output}" | sed 's/^/    | /';
    return 1;
  fi;
  if printf '%s\n' "${last_output}" | grep -q 'STOP: apprentice\.service'; then
    echo "    a STOP line names the stopped apprentice";
    return 1;
  fi;
}

test_setup_refuses_unreadable_checksum() {
  # A checksum that cannot be read leaves an empty value in the baseline:
  # setup says the baseline cannot be used and fails, never "baseline
  # recorded".
  local wrapper="${test_home}/sha256sum_fails";
  mkdir -p -- "${wrapper}";
  printf '#!/usr/bin/env bash\nexit 1\n' > "${wrapper}/sha256sum";
  chmod 755 -- "${wrapper}/sha256sum";
  PATH="${wrapper}:${PATH}" quiet bash scripts/setup.sh;
  expect_status 1 || return 1;
  expect_output "cannot be used" || return 1;
  if printf '%s' "${last_output}" | grep -qF "baseline recorded"; then
    echo "    claimed the baseline was recorded";
    return 1;
  fi;
}

test_inject_f5_reports_failed_restart() {
  # F5 restarts the apprentice on another port, which should succeed. When
  # the restart itself fails, inject says the injection failed partway and
  # exits 1, never "F5 injected".
  setup_lab || return 1;
  local wrapper="${test_home}/systemctl_restart_fails";
  local real_systemctl;
  # Resolve systemctl and PATH inside the lab, so in stand-in mode the
  # wrapper sits ahead of the stand-ins and hands everything else to them.
  real_systemctl="$(in_lab command -v systemctl)" || { echo "    systemctl not found"; return 1; };
  local lab_path;
  lab_path="$(in_lab printenv PATH)" || return 1;
  mkdir -p -- "${wrapper}";
  # shellcheck disable=SC2016  # the wrapper's own variables expand when it runs
  printf '#!/usr/bin/env bash\nif [ "${1:-}" = "--user" ] && [ "${2:-}" = "restart" ]; then exit 1; fi;\nexec "%s" "$@"\n' "${real_systemctl}" > "${wrapper}/systemctl";
  chmod 755 -- "${wrapper}/systemctl";
  quiet env PATH="${wrapper}:${lab_path}" bash scripts/fault.sh inject F5;
  expect_status 1 || return 1;
  expect_output "injection failed partway" || return 1;
  if printf '%s' "${last_output}" | grep -qF "F5 injected"; then
    echo "    reported F5 injected after a failed restart";
    return 1;
  fi;
}

test_reset_stops_when_evidence_fails() {
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F1 || return 1;
  settle;
  rm -rf -- "${module}/evidence";
  : > "${module}/evidence";
  quiet bash scripts/fault.sh reset;
  rm -f -- "${module}/evidence";
  expect_status 1 || return 1;
  expect_output "evidence capture failed, so the configuration, unit files, and units were not changed" || return 1;
  grep -q '^APPRENTICE_MODE=invalid$' -- "${module}/configuration/apprentice.environment" || { echo "    reset changed the configuration anyway"; return 1; };
}

test_reset_refuses_unit_file_not_from_lab() {
  # Reset checks every path it writes before writing any: a unit file this
  # lab did not write, either unit, stops it with the configuration still as
  # the fault left it, the file byte for byte as it was, and no evidence
  # bundle written.
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F1 || return 1;
  settle;
  local marker;
  marker="$(sed -n 's/^unit_marker="\(.*\)";$/\1/p' "${module}/scripts/library.sh")";
  [ -n "${marker}" ] || { echo "    fixture: no unit marker in library.sh"; return 1; };
  local configuration_f1="${test_home}/configuration.f1";
  cp -- "${module}/configuration/apprentice.environment" "${configuration_f1}" || return 1;
  local unit;
  local saved="${test_home}/unit.saved";
  local unmarked="${test_home}/unit.unmarked";
  local bundles_before;
  local reset_status;
  local reset_output;
  local unmarked_kept;
  for unit in wellspring.service apprentice.service; do
    cp -- "$(unit_dir)/${unit}" "${saved}" || return 1;
    grep -vxF -- "${marker}" "${saved}" > "${unmarked}" || { echo "    fixture: could not remove the marker from ${unit}"; return 1; };
    cmp -s -- "${saved}" "${unmarked}" && { echo "    fixture: removing the marker from ${unit} changed nothing"; return 1; };
    grep -qxF -- "${marker}" "${unmarked}" && { echo "    fixture: ${unit} still carries the marker"; return 1; };
    cp -- "${unmarked}" "$(unit_dir)/${unit}" || return 1;
    bundles_before="$(bundle_count)" || { echo "${bundles_before}"; return 1; };
    quiet bash scripts/fault.sh reset;
    reset_status="${last_status}";
    reset_output="${last_output}";
    unmarked_kept="no";
    if [ -f "$(unit_dir)/${unit}" ] && [ ! -L "$(unit_dir)/${unit}" ] && cmp -s -- "${unmarked}" "$(unit_dir)/${unit}"; then
      unmarked_kept="yes";
    fi;
    cp -- "${saved}" "$(unit_dir)/${unit}" || { echo "    fixture: could not put ${unit} back"; return 1; };
    last_output="${reset_output}";
    [ "${reset_status}" = "1" ] || { echo "    ${unit}: reset exited ${reset_status}, expected 1"; return 1; };
    expect_output "STOP: $(unit_dir)/${unit} was not written by this lab, so reset changed nothing; move it aside and run reset again" || return 1;
    cmp -s -- "${configuration_f1}" "${module}/configuration/apprentice.environment" || { echo "    ${unit}: reset changed the configuration before refusing"; return 1; };
    [ "${unmarked_kept}" = "yes" ] || { echo "    ${unit}: reset changed a unit file it did not write"; return 1; };
    [ "$(bundle_count)" = "${bundles_before}" ] || { echo "    ${unit}: a refused reset wrote an evidence bundle"; return 1; };
  done;
}

bundle_count() {
  # bundle_count: how many evidence bundles this test's module holds. No
  # evidence directory yet is 0; a link, a non-directory, or a listing that
  # fails there is a failure, never a count.
  if [ ! -e "${module}/evidence" ] && [ ! -L "${module}/evidence" ]; then
    echo 0;
    return 0;
  fi;
  if [ -L "${module}/evidence" ] || [ ! -d "${module}/evidence" ]; then
    echo "    ${module}/evidence is a link or not a directory";
    return 1;
  fi;
  local listing;
  listing="$(find "${module}/evidence" -mindepth 1 -maxdepth 1 -type d -printf x)" || { echo "    cannot list ${module}/evidence"; return 1; };
  echo "${#listing}";
}

test_reset_refuses_wrong_layout() {
  # Each wrong shape at a path reset writes stops it before it writes
  # anything: the configuration stays byte for byte as F1 left it, the shape
  # is left in place byte for byte, no evidence bundle is written, and
  # neither shell options from the environment nor a name ending in a
  # newline can skip the drop-in listing. A directory this account cannot
  # search, write, or list stops it too, and each STOP line ends with the
  # advice it gives. Afterwards an ordinary reset still works, and replaces
  # a unit file made read-only.
  setup_lab || return 1;
  quiet bash scripts/fault.sh inject F1 || return 1;
  settle;
  local units;
  units="$(unit_dir)";
  local dropin_directory="${units}/apprentice.service.d";
  local dropin_file="${dropin_directory}/50-lab-override.conf";
  local configuration_directory="${module}/configuration";
  local configuration="${configuration_directory}/apprentice.environment";
  local configuration_f1="${test_home}/configuration.f1";
  local configuration_saved="${test_home}/configuration.saved";
  local second_name="${test_home}/unit.second_name";
  local unit_saved="${test_home}/unit.saved";
  local elsewhere="${test_home}/elsewhere";
  local marker;
  marker="$(sed -n 's/^unit_marker="\(.*\)";$/\1/p' "${module}/scripts/library.sh")";
  [ -n "${marker}" ] || { echo "    fixture: no unit marker in library.sh"; return 1; };
  cp -- "${configuration}" "${configuration_f1}" || return 1;
  grep -q '^APPRENTICE_MODE=invalid$' -- "${configuration_f1}" || { echo "    fixture: F1 did not change the configuration"; return 1; };
  local foreign_text="[Service]
# not this lab's";
  local foreign_expected="${test_home}/foreign.expected";
  printf '%s\n' "${foreign_text}" > "${foreign_expected}" || return 1;
  local marked_expected="${test_home}/marked.expected";
  printf '%s\n[Service]\n' "${marker}" > "${marked_expected}" || return 1;
  local not_directory_expected="${test_home}/not_directory.expected";
  printf 'not a directory\n' > "${not_directory_expected}" || return 1;
  local move="; move it aside and run reset again";
  local fix="; fix it and run reset again";
  local want_also;
  local layout;
  local want;
  local options;
  local bundles_before;
  local bundles_after;
  local reset_status;
  local reset_output;
  local configuration_kept;
  local shape_kept;
  local layouts="configuration_directory configuration_link hard_link apprentice_hard_link unit_fifo dropin_not_directory dropin_directory_link dropin_fifo dropin_file_link dropin_hard_link unmarked_dropin foreign_entry foreign_entry_noglob foreign_entry_failglob foreign_hidden foreign_case_variant foreign_two_entries foreign_newline foreign_newline_beside_lab_file dropin_no_search dropin_no_write dropin_unreadable configuration_directory_no_search configuration_directory_no_write unit_directory_no_search unit_directory_no_write";
  for layout in ${layouts}; do
    # In real mode the unit directory is the real one, which the running
    # manager reads; its mode is changed in stand-in mode only.
    if [ "${layout#unit_directory_}" != "${layout}" ] && [ "${mode}" = "real" ]; then
      continue;
    fi;
    # Count before any mode changes, so a failed count never leaves a
    # directory this account cannot clean up.
    bundles_before="$(bundle_count)" || { echo "${bundles_before}"; return 1; };
    options="";
    want_also="";
    case "${layout}" in
      configuration_directory)
        mv -- "${configuration}" "${configuration_saved}" && mkdir -- "${configuration}" || return 1;
        want="STOP: ${configuration} is a link, a second name for another file, or not a regular file, so reset changed nothing${move}";
        ;;
      configuration_link)
        mv -- "${configuration}" "${configuration_saved}" && cp -- "${configuration_f1}" "${elsewhere}" && ln -s -- "${elsewhere}" "${configuration}" || return 1;
        want="STOP: ${configuration} is a link, a second name for another file, or not a regular file, so reset changed nothing${move}";
        ;;
      hard_link)
        cp -- "${units}/wellspring.service" "${unit_saved}" && ln -- "${units}/wellspring.service" "${second_name}" || return 1;
        want="STOP: ${units}/wellspring.service is a link, a second name for another file, or not a regular file, so reset changed nothing${move}";
        ;;
      apprentice_hard_link)
        cp -- "${units}/apprentice.service" "${unit_saved}" && ln -- "${units}/apprentice.service" "${second_name}" || return 1;
        want="STOP: ${units}/apprentice.service is a link, a second name for another file, or not a regular file, so reset changed nothing${move}";
        ;;
      unit_fifo)
        mv -- "${units}/wellspring.service" "${unit_saved}" && mkfifo -- "${units}/wellspring.service" || return 1;
        want="STOP: ${units}/wellspring.service is a link, a second name for another file, or not a regular file, so reset changed nothing${move}";
        ;;
      dropin_not_directory)
        printf 'not a directory\n' > "${dropin_directory}" || return 1;
        want="STOP: ${dropin_directory} is a link or not a directory, so reset changed nothing${move}";
        ;;
      dropin_directory_link)
        mkdir -- "${elsewhere}" && ln -s -- "${elsewhere}" "${dropin_directory}" || return 1;
        want="STOP: ${dropin_directory} is a link or not a directory, so reset changed nothing${move}";
        ;;
      dropin_fifo)
        mkdir -- "${dropin_directory}" && mkfifo -- "${dropin_file}" || return 1;
        want="STOP: ${dropin_file} is a link, a second name for another file, not a regular file, or was not written by this lab, so reset changed nothing${move}";
        ;;
      dropin_file_link)
        printf '%s\n[Service]\n' "${marker}" > "${elsewhere}" && mkdir -- "${dropin_directory}" && ln -s -- "${elsewhere}" "${dropin_file}" || return 1;
        want="STOP: ${dropin_file} is a link, a second name for another file, not a regular file, or was not written by this lab, so reset changed nothing${move}";
        ;;
      unmarked_dropin)
        mkdir -- "${dropin_directory}" && printf '%s\n' "${foreign_text}" > "${dropin_file}" || return 1;
        want="STOP: ${dropin_file} is a link, a second name for another file, not a regular file, or was not written by this lab, so reset changed nothing${move}";
        ;;
      foreign_entry*)
        mkdir -- "${dropin_directory}" && printf '%s\n' "${foreign_text}" > "${dropin_directory}/10-mine.conf" || return 1;
        want="STOP: ${dropin_directory}/10-mine.conf was not written by this lab, so reset changed nothing${move}";
        [ "${layout}" = "foreign_entry_noglob" ] && options="SHELLOPTS=noglob";
        [ "${layout}" = "foreign_entry_failglob" ] && options="BASHOPTS=failglob";
        ;;
      foreign_hidden)
        mkdir -- "${dropin_directory}" && printf '%s\n' "${foreign_text}" > "${dropin_directory}/.mine" || return 1;
        want="STOP: ${dropin_directory}/.mine was not written by this lab, so reset changed nothing${move}";
        ;;
      foreign_newline)
        mkdir -- "${dropin_directory}" && printf '%s\n' "${foreign_text}" > "${dropin_file}"$'\n' || return 1;
        want="STOP: $(printf '%q' "${dropin_file}"$'\n') was not written by this lab, so reset changed nothing${move}";
        ;;
      foreign_newline_beside_lab_file)
        mkdir -- "${dropin_directory}" && printf '%s\n[Service]\n' "${marker}" > "${dropin_file}" && printf '%s\n' "${foreign_text}" > "${dropin_file}"$'\n' || return 1;
        want="STOP: $(printf '%q' "${dropin_file}"$'\n') was not written by this lab, so reset changed nothing${move}";
        ;;
      dropin_hard_link)
        cp -- "${marked_expected}" "${elsewhere}" && mkdir -- "${dropin_directory}" && ln -- "${elsewhere}" "${dropin_file}" || return 1;
        want="STOP: ${dropin_file} is a link, a second name for another file, not a regular file, or was not written by this lab, so reset changed nothing${move}";
        ;;
      foreign_case_variant)
        mkdir -- "${dropin_directory}" && cp -- "${marked_expected}" "${dropin_directory}/50-LAB-OVERRIDE.CONF" || return 1;
        want="STOP: ${dropin_directory}/50-LAB-OVERRIDE.CONF was not written by this lab, so reset changed nothing${move}";
        ;;
      foreign_two_entries)
        mkdir -- "${dropin_directory}" && cp -- "${foreign_expected}" "${dropin_directory}/10-mine.conf" && cp -- "${foreign_expected}" "${dropin_directory}/20-mine.conf" || return 1;
        want="";
        ;;
      dropin_no_write)
        mkdir -- "${dropin_directory}" && cp -- "${marked_expected}" "${dropin_file}" && chmod 500 -- "${dropin_directory}" || return 1;
        want="STOP: ${dropin_directory} is not a directory this account can search and write, so reset changed nothing${fix}";
        ;;
      configuration_directory_no_write)
        chmod 500 -- "${configuration_directory}" || return 1;
        want="STOP: ${configuration_directory} is not a directory this account can search and write, so reset changed nothing${fix}";
        ;;
      unit_directory_no_write)
        chmod 500 -- "${units}" || return 1;
        want="STOP: ${units} is not a directory this account can search and write, so reset changed nothing${fix}";
        ;;
      dropin_no_search)
        mkdir -- "${dropin_directory}" && printf '%s\n' "${foreign_text}" > "${dropin_file}" && chmod 600 -- "${dropin_directory}" || return 1;
        want="STOP: ${dropin_directory} is not a directory this account can search and write, so reset changed nothing${fix}";
        ;;
      dropin_unreadable)
        mkdir -- "${dropin_directory}" && printf '%s\n' "${foreign_text}" > "${dropin_directory}/10-mine.conf" && chmod 300 -- "${dropin_directory}" || return 1;
        want="STOP: cannot list ${dropin_directory} (find: ";
        want_also="), so reset changed nothing${fix}";
        ;;
      configuration_directory_no_search)
        chmod 600 -- "${configuration_directory}" || return 1;
        want="STOP: ${configuration_directory} is not a directory this account can search and write, so reset changed nothing${fix}";
        ;;
      unit_directory_no_search)
        chmod 600 -- "${units}" || return 1;
        want="STOP: ${units} is not a directory this account can search and write, so reset changed nothing${fix}";
        ;;
    esac;
    if [ -n "${options}" ]; then
      quiet env "${options}" timeout 30 bash scripts/fault.sh reset;
    else
      quiet timeout 30 bash scripts/fault.sh reset;
    fi;
    reset_status="${last_status}";
    reset_output="${last_output}";
    configuration_kept="no";
    shape_kept="no";
    # Put access back first, so a failed check below never leaves a
    # directory this account cannot clean up.
    case "${layout}" in
      dropin_no_search|dropin_no_write|dropin_unreadable) chmod 700 -- "${dropin_directory}" || return 1 ;;
      configuration_directory_no_search|configuration_directory_no_write) chmod 700 -- "${configuration_directory}" || return 1 ;;
      unit_directory_no_search|unit_directory_no_write) chmod 700 -- "${units}" || return 1 ;;
    esac;
    bundles_after="$(bundle_count)" || { echo "${bundles_after}"; return 1; };
    case "${layout}" in
      configuration_directory)
        [ -d "${configuration}" ] && [ ! -L "${configuration}" ] && [ -z "$(find "${configuration}" -mindepth 1 -print -quit)" ] && shape_kept="yes";
        if ! { rmdir -- "${configuration}" && mv -- "${configuration_saved}" "${configuration}"; }; then echo "    fixture: could not put the configuration back"; return 1; fi;
        ;;
      configuration_link)
        [ -L "${configuration}" ] && [ "$(readlink -- "${configuration}")" = "${elsewhere}" ] && cmp -s -- "${configuration_f1}" "${elsewhere}" && shape_kept="yes";
        if ! { rm -f -- "${configuration}" "${elsewhere}" && mv -- "${configuration_saved}" "${configuration}"; }; then echo "    fixture: could not put the configuration back"; return 1; fi;
        ;;
      hard_link)
        [ "$(stat -c %h -- "${second_name}")" = "2" ] && [ "$(stat -c %i -- "${second_name}")" = "$(stat -c %i -- "${units}/wellspring.service")" ] && cmp -s -- "${unit_saved}" "${second_name}" && shape_kept="yes";
        rm -f -- "${second_name}" "${unit_saved}" || return 1;
        ;;
      apprentice_hard_link)
        [ "$(stat -c %h -- "${second_name}")" = "2" ] && [ "$(stat -c %i -- "${second_name}")" = "$(stat -c %i -- "${units}/apprentice.service")" ] && cmp -s -- "${unit_saved}" "${second_name}" && shape_kept="yes";
        rm -f -- "${second_name}" "${unit_saved}" || return 1;
        ;;
      unit_fifo)
        [ -p "${units}/wellspring.service" ] && shape_kept="yes";
        if ! { rm -f -- "${units}/wellspring.service" && mv -- "${unit_saved}" "${units}/wellspring.service"; }; then echo "    fixture: could not put the unit file back"; return 1; fi;
        ;;
      dropin_not_directory)
        [ -f "${dropin_directory}" ] && cmp -s -- "${not_directory_expected}" "${dropin_directory}" && shape_kept="yes";
        rm -f -- "${dropin_directory}" || return 1;
        ;;
      dropin_directory_link)
        [ -L "${dropin_directory}" ] && [ -z "$(find "${elsewhere}" -mindepth 1 -print -quit)" ] && shape_kept="yes";
        rm -f -- "${dropin_directory}" && rmdir -- "${elsewhere}" || return 1;
        ;;
      dropin_fifo)
        [ -p "${dropin_file}" ] && shape_kept="yes";
        rm -f -- "${dropin_file}" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      dropin_file_link)
        [ -L "${dropin_file}" ] && [ "$(readlink -- "${dropin_file}")" = "${elsewhere}" ] && cmp -s -- "${marked_expected}" "${elsewhere}" && shape_kept="yes";
        rm -f -- "${dropin_file}" "${elsewhere}" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      dropin_hard_link)
        [ "$(stat -c %h -- "${dropin_file}")" = "2" ] && [ "$(stat -c %i -- "${dropin_file}")" = "$(stat -c %i -- "${elsewhere}")" ] && cmp -s -- "${marked_expected}" "${elsewhere}" && shape_kept="yes";
        rm -f -- "${dropin_file}" "${elsewhere}" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      foreign_case_variant)
        cmp -s -- "${marked_expected}" "${dropin_directory}/50-LAB-OVERRIDE.CONF" && [ ! -e "${dropin_file}" ] && shape_kept="yes";
        rm -f -- "${dropin_directory}/50-LAB-OVERRIDE.CONF" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      foreign_two_entries)
        cmp -s -- "${foreign_expected}" "${dropin_directory}/10-mine.conf" && cmp -s -- "${foreign_expected}" "${dropin_directory}/20-mine.conf" && shape_kept="yes";
        rm -f -- "${dropin_directory}/10-mine.conf" "${dropin_directory}/20-mine.conf" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      dropin_no_write)
        cmp -s -- "${marked_expected}" "${dropin_file}" && shape_kept="yes";
        rm -f -- "${dropin_file}" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      unmarked_dropin|dropin_no_search)
        [ -f "${dropin_file}" ] && cmp -s -- "${foreign_expected}" "${dropin_file}" && shape_kept="yes";
        rm -f -- "${dropin_file}" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      foreign_entry*|dropin_unreadable)
        [ -f "${dropin_directory}/10-mine.conf" ] && cmp -s -- "${foreign_expected}" "${dropin_directory}/10-mine.conf" && shape_kept="yes";
        rm -f -- "${dropin_directory}/10-mine.conf" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      foreign_hidden)
        [ -f "${dropin_directory}/.mine" ] && cmp -s -- "${foreign_expected}" "${dropin_directory}/.mine" && shape_kept="yes";
        rm -f -- "${dropin_directory}/.mine" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      foreign_newline)
        [ -f "${dropin_file}"$'\n' ] && cmp -s -- "${foreign_expected}" "${dropin_file}"$'\n' && [ ! -e "${dropin_file}" ] && shape_kept="yes";
        rm -f -- "${dropin_file}"$'\n' && rmdir -- "${dropin_directory}" || return 1;
        ;;
      foreign_newline_beside_lab_file)
        [ -f "${dropin_file}"$'\n' ] && cmp -s -- "${foreign_expected}" "${dropin_file}"$'\n' && cmp -s -- "${marked_expected}" "${dropin_file}" && shape_kept="yes";
        rm -f -- "${dropin_file}"$'\n' "${dropin_file}" && rmdir -- "${dropin_directory}" || return 1;
        ;;
      configuration_directory_no_search|configuration_directory_no_write|unit_directory_no_search|unit_directory_no_write)
        shape_kept="yes";
        ;;
    esac;
    [ -f "${configuration}" ] && [ ! -L "${configuration}" ] && cmp -s -- "${configuration_f1}" "${configuration}" && configuration_kept="yes";
    last_output="${reset_output}";
    [ "${reset_status}" = "1" ] || { echo "    ${layout}: reset exited ${reset_status}, expected 1 (124 means it hung)"; printf '%s\n' "${reset_output}" | sed 's/^/    | /'; return 1; };
    if [ "${layout}" = "foreign_two_entries" ]; then
      # Either entry may be found first; the line names exactly one.
      if ! printf '%s\n' "${reset_output}" | grep -qxF -e "fault.sh: STOP: ${dropin_directory}/10-mine.conf was not written by this lab, so reset changed nothing${move}" -e "fault.sh: STOP: ${dropin_directory}/20-mine.conf was not written by this lab, so reset changed nothing${move}"; then
        echo "    ${layout}: no STOP line naming exactly one of the two foreign entries";
        printf '%s\n' "${reset_output}" | sed 's/^/    | /';
        return 1;
      fi;
    else
      expect_output "${want}" || { echo "    ${layout}"; return 1; };
    fi;
    if [ -n "${want_also}" ]; then
      expect_output "${want_also}" || { echo "    ${layout}"; return 1; };
    fi;
    [ "${configuration_kept}" = "yes" ] || { echo "    ${layout}: reset changed the configuration before refusing"; return 1; };
    [ "${shape_kept}" = "yes" ] || { echo "    ${layout}: reset changed the path it refused"; return 1; };
    [ "${bundles_after}" = "${bundles_before}" ] || { echo "    ${layout}: a refused reset wrote an evidence bundle"; return 1; };
  done;
  # The lab's own empty drop-in directory, as F5's restore leaves it, is
  # removed, not refused, even with noglob arriving from the environment;
  # a unit file made read-only is replaced; and the configuration comes back
  # byte for byte from the baseline.
  mkdir -- "${dropin_directory}" && chmod 444 -- "${units}/wellspring.service" || return 1;
  quiet env SHELLOPTS=noglob timeout 60 bash scripts/fault.sh reset;
  expect_status 0 || return 1;
  if ! { [ -f "${units}/wellspring.service" ] && [ -w "${units}/wellspring.service" ] && cmp -s -- "${module}/state/baseline/wellspring.service" "${units}/wellspring.service"; }; then
    echo "    reset did not replace the read-only wellspring unit file from the baseline";
    return 1;
  fi;
  if [ -e "${dropin_directory}" ] || [ -L "${dropin_directory}" ]; then
    echo "    reset left the empty drop-in directory";
    return 1;
  fi;
  cmp -s -- "${module}/state/baseline/apprentice.environment" "${configuration}" || { echo "    reset did not restore the configuration from the baseline"; return 1; };
  return 0;
}

test_teardown_names_inactive_unit_whose_file_is_gone() {
  # The lab's unit file is gone and its unit is stopped: there is nothing
  # to stop, and teardown says it left the unit rather than skipping it
  # without a word.
  setup_lab || return 1;
  quiet systemctl --user stop apprentice.service;
  rm -f -- "$(unit_dir)/apprentice.service";
  quiet bash scripts/teardown.sh;
  expect_status 0 || return 1;
  expect_output "left apprentice.service: its unit file $(unit_dir)/apprentice.service is gone and the unit is not running" || return 1;
  if printf '%s' "${last_output}" | grep -qF "STOP: apprentice.service"; then
    echo "    teardown refused a stopped unit whose file is gone";
    return 1;
  fi;
}

test_evidence_records_failed_find() {
  # A find that fails over the drop-in directory leaves its status in
  # metadata.txt; the bundle is still complete.
  setup_lab || return 1;
  local wrapper="${test_home}/find_fails";
  mkdir -p -- "${wrapper}" "$(unit_dir)/apprentice.service.d";
  printf '#!/usr/bin/env bash\necho "find: simulated failure" >&2\nexit 1\n' > "${wrapper}/find";
  chmod 755 -- "${wrapper}/find";
  PATH="${wrapper}:${PATH}" quiet bash scripts/evidence.sh find-fails;
  local evidence_status="${last_status}";
  rmdir -- "$(unit_dir)/apprentice.service.d";
  [ "${evidence_status}" = "0" ] || { echo "    evidence exited ${evidence_status}, expected 0"; return 1; };
  grep -qxF -- "[find exit status 1]" "$(newest_bundle)/metadata.txt" || { echo "    metadata.txt does not record the failed find"; return 1; };
}

test_evidence_bundle_is_private() {
  # A bundle holds listeners, paths, owners, and the journal: only its
  # owner may read it, whatever umask the shell had. Every entry is a
  # directory of mode 700 or a regular file of mode 600, and a listing that
  # fails is a failure, never a pass.
  setup_lab || return 1;
  ( umask 022; in_lab bash scripts/evidence.sh private >/dev/null 2>&1 ) || { echo "    evidence failed"; return 1; };
  local bundle;
  bundle="$(newest_bundle)";
  [ -n "${bundle}" ] || { echo "    no bundle found"; return 1; };
  [ "$(stat -c '%a' -- "${bundle}")" = "700" ] || { echo "    bundle directory mode $(stat -c '%a' -- "${bundle}"), expected 700"; return 1; };
  local first_file;
  first_file="$(find "${bundle}" -mindepth 1 -type f -print -quit)" || { echo "    cannot list ${bundle}"; return 1; };
  [ -n "${first_file}" ] || { echo "    bundle holds no files"; return 1; };
  local open_file;
  open_file="$(find "${bundle}" -mindepth 1 \( -type d ! -perm 700 -o -type f ! -perm 600 -o ! -type d ! -type f \) -print -quit)" || { echo "    cannot list ${bundle}"; return 1; };
  [ -z "${open_file}" ] || { echo "    ${open_file}: $(stat -c '%F, mode %a' -- "${open_file}"), expected a directory of mode 700 or a regular file of mode 600"; return 1; };
}

test_stand_in_skips_non_regular_dropin() {
  # The stand-in manager, like systemd, lists only regular files (or links
  # to them) as drop-ins: a FIFO named *.conf is neither read nor listed,
  # so it cannot stall a test, while the regular one beside it is listed.
  # Stand-in mode only.
  setup_lab || return 1;
  local dropin_directory;
  dropin_directory="$(unit_dir)/apprentice.service.d";
  mkdir -- "${dropin_directory}" && mkfifo -- "${dropin_directory}/10-fifo.conf" && printf '[Service]\n' > "${dropin_directory}/20-regular.conf" || return 1;
  quiet timeout 30 systemctl --user daemon-reload;
  local reload_status="${last_status}";
  quiet timeout 30 systemctl --user show apprentice.service --property=DropInPaths --value;
  local show_status="${last_status}";
  local show_output="${last_output}";
  rm -f -- "${dropin_directory}/10-fifo.conf" "${dropin_directory}/20-regular.conf" && rmdir -- "${dropin_directory}" || return 1;
  quiet systemctl --user daemon-reload || { echo "    daemon-reload failed after cleanup"; return 1; };
  [ "${reload_status}" = "0" ] || { echo "    daemon-reload exited ${reload_status}, expected 0 (124 means it hung)"; return 1; };
  [ "${show_status}" = "0" ] || { echo "    show exited ${show_status}, expected 0 (124 means it hung)"; return 1; };
  if printf '%s' "${show_output}" | grep -qF '10-fifo.conf'; then
    echo "    the FIFO was listed as a drop-in: ${show_output}";
    return 1;
  fi;
  if ! printf '%s' "${show_output}" | grep -qF '20-regular.conf'; then
    echo "    the regular drop-in beside the FIFO was not listed: ${show_output:-nothing}";
    return 1;
  fi;
}

# --- real mode: the tests that need no stand-in --------------------------------

# Every test here drives the real manager, the real journal, and the real
# systemd-analyze. A few swap one command or one property for a failure path
# (a failing sha256sum, a FragmentPath from elsewhere) while the real manager
# answers everything else. Tests that need the whole stand-in (a failing ss,
# a missing user manager, a fake root, a stand-in curl) run in stand-in mode
# only.
real_tests="setup_then_check_passes setup_refuses_filesystem_ignoring_mode setup_refuses_failed_health_transfer setup_refuses_unwritten_baseline setup_refuses_unreadable_checksum evidence_reports_unwritten_file teardown_leaves_foreign_running_unit teardown_leaves_running_unit_whose_file_is_gone teardown_leaves_unit_loaded_from_elsewhere teardown_names_stopped_unit_loaded_from_elsewhere inject_f5_reports_failed_restart setup_twice_refused setup_refuses_port_in_use
setup_refuses_broken_unit setup_accepts_lab_sh_module_layout
check_catches_unit_edit check_catches_apprentice_unit_edit check_reports_health_reply
check_catches_hand_started_process
f1_configuration f1_restart_without_fixing_does_not_clear f2_access f2_widened_mode_does_not_clear
f3_unit_definition f4_dependency f5_effective_definition
f5_dropin_removed_without_reload_does_not_clear scry_catches_leftover_dropin
reset_f1 reset_f2 reset_f3 reset_f4 reset_f5 reset_refuses_unit_file_not_from_lab reset_refuses_wrong_layout
inject_refused_while_fault_active inject_refused_on_unhealthy_lab blind_hides_until_revealed
scry_clean_lab_clear scry_waits_for_listeners scry_catches_restart_in_window evidence_never_overwrites
teardown_twice_clean teardown_removes_fault_dropin teardown_captures_evidence_before_clearing
teardown_stops_on_leftover_listener teardown_clears_failed_units runbook_f1_page
runbook_f1_e7_catches_changed_unit runbook_f1_e7_catches_unreloaded_unit
runbook_f1_e6_catches_empty_dropin_directory runbook_f1_e6_catches_wellspring_runtime_dropin runbook_f1_e1_reports_diff_error
runbook_f1_fault_time_empty_prints_nothing runbook_f1_e8_catches_manager_environment
reset_stops_when_evidence_fails runbook_f1_e5_catches_http_error
runbook_f1_e7_catches_unexpected_path runbook_f1_module_directory_missing_prints_nothing
scry_catches_configuration_change_in_window runbook_f1_e1_reports_unreadable_configuration
scry_rejects_bad_window scry_refuses_unrecorded_clearance scry_catches_loaded_dropin
scry_catches_manager_environment scry_rejects_failed_health_transfer scry_refuses_bad_fault_record
scry_refuses_malformed_baseline scry_catches_listener_owned_by_another_process
scry_history_never_claims_unfinished_clearance
check_catches_manager_environment scry_catches_listener_on_fault_port scry_catches_runtime_dropin
scry_refuses_invalid_fault_record_shape scry_catches_linked_lab_files
runbook_f2_page runbook_f2_action_stops_when_contents_differ
runbook_f3_page runbook_f3_v2_catches_skipped_reload runbook_f4_page
runbook_f4_guard_catches_changed_wellspring_unit runbook_f5_page
runbook_f5_remove_stops_on_foreign_file
repository_public_text teardown_removes_directories_it_created
teardown_leaves_nonempty_created_directory";

# --- run ----------------------------------------------------------------------

echo "== Systemd Fault Lab tests, ${mode} mode, $(date +%Y-%m-%dT%H:%M:%S%:z) ==";
if [ "${mode}" = "real" ]; then
  if ! systemctl --user show-environment >/dev/null 2>&1; then
    echo "run_all_tests: --real needs a systemd user manager";
    rm -rf -- "${scratch_root}";
    exit 2;
  fi;
  echo "systemd: $(systemctl --version | head -n 1)";
  # Real mode uses the real HOME and unit directory, so it refuses to run
  # over an existing setup.
  if [ -e "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/apprentice.service" ]; then
    echo "run_all_tests: apprentice.service already exists; tear down the lab first";
    rm -rf -- "${scratch_root}";
    exit 2;
  fi;
  echo "user: $(id -un); groups: $(id -Gn)";
  only="${TEST_ONLY:-}";
  for test_name in ${real_tests}; do
    if [ -n "${only}" ] && [ "${test_name}" != "${only}" ]; then
      continue;
    fi;
    run_test "${test_name}" "test_${test_name}";
  done;
else
  only="${TEST_ONLY:-}";
  for test_function in $(declare -F | awk '{ print $3 }' | grep '^test_'); do
    if [ -n "${only}" ] && [ "${test_function#test_}" != "${only}" ]; then
      continue;
    fi;
    run_test "${test_function#test_}" "${test_function}";
  done;
  if [ -z "${only}" ] || [ "${only}" = "python_unit_tests" ]; then
    echo "-- Python unit tests --";
    python_output="$(python3 -m unittest discover -s "${repository_directory}/test" -p 'test_*.py' 2>&1)";
    python_status=$?;
    printf '%s\n' "${python_output}" | tail -n 3;
  fi;
  if [ -n "${only}" ] && [ "${only}" != "python_unit_tests" ]; then
    :;
  elif [ "${python_status}" -eq 0 ] && ! printf '%s\n' "${python_output}" | grep -qE '^Ran [1-9][0-9]* tests? in '; then
    # Exit 0 with no test run is not a pass: nothing was checked.
    echo "FAIL python_unit_tests: no Python test ran";
    failed=$((failed + 1));
    failed_names="${failed_names} python_unit_tests";
  elif [ "${python_status}" -eq 0 ]; then
    echo "ok   python_unit_tests";
    passed=$((passed + 1));
  else
    echo "FAIL python_unit_tests";
    failed=$((failed + 1));
    failed_names="${failed_names} python_unit_tests";
  fi;
fi;

rm -rf -- "${scratch_root}";
echo "== ${passed} passed, ${failed} failed ==";
if [ $((passed + failed)) -eq 0 ]; then
  # A run that checked nothing never reports success.
  echo "NOTHING RAN: no test matched${only:+ TEST_ONLY=${only}}";
  exit 2;
fi;
if [ "${failed}" -ne 0 ]; then
  echo "failed:${failed_names}";
  exit 1;
fi;
exit 0;
