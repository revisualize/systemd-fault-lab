#!/usr/bin/env bash
#
# run_mutation_controls.sh: prove the tests can fail.
# Revision: 3
# Updated:  2026-12
#
# Each control copies the repository, plants one deliberate defect (an
# exact text replacement that must match exactly once), and runs the one
# test named to catch it. The control passes only when that test FAILS.
# A test that still passes with the defect in place proves nothing.
#
# A control counts as caught only when its named test ran and failed. A
# line without exactly five fields, a test name the suite does not define,
# a run that checked nothing (exit 2), and a run past the time limit are
# reported as not applied, never as caught.
#
# Usage: bash test/run_mutation_controls.sh
# Environment: CONTROLS_FILE (default test/mutation_controls.txt);
#   MUTATION_TEST_SECONDS, the limit for one control's test (default 900).
# Exit 0 every defect caught; 1 any missed, timed out, or not applied;
# 2 the list holds no defects.

set -u;

repository_directory="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)";
scratch_root="$(mktemp -d -t systemd_fault_lab_mutations_XXXXXX)" || exit 1;
caught=0;
missed=0;
broken=0;
limit_seconds="${MUTATION_TEST_SECONDS:-900}";
case "${limit_seconds}" in
  ''|*[!0-9]*|0) echo "run_mutation_controls: MUTATION_TEST_SECONDS must be a whole number of seconds above 0"; rm -rf -- "${scratch_root}"; exit 2 ;;
esac;

# Tab-separated: id, file, exact text, replacement, test that must fail.
controls_file="${CONTROLS_FILE:-${repository_directory}/test/mutation_controls.txt}";

echo "== Planted defects, $(date +%Y-%m-%dT%H:%M:%S%:z) ==";
while IFS= read -r control_line || [ -n "${control_line}" ]; do
  case "${control_line}" in ''|'#'*) continue ;; esac;
  # Split on tabs by hand: read with a tab in IFS joins two tabs into one,
  # so an empty replacement would move the test name into its place.
  fields=();
  remainder="${control_line}";
  while [[ "${remainder}" == *$'\t'* ]]; do
    fields+=("${remainder%%$'\t'*}");
    remainder="${remainder#*$'\t'}";
  done;
  fields+=("${remainder}");
  control_id="${fields[0]}";
  if [ "${#fields[@]}" -ne 5 ]; then
    echo "BROKEN ${control_id}: the line has ${#fields[@]} tab-separated fields, need 5";
    broken=$((broken + 1));
    continue;
  fi;
  relative_file="${fields[1]}";
  original="${fields[2]}";
  replacement="${fields[3]}";
  test_name="${fields[4]}";
  if [ -z "${control_id}" ] || [ -z "${relative_file}" ] || [ -z "${original}" ] || [ -z "${test_name}" ]; then
    echo "BROKEN ${control_id:-(no id)}: id, file, exact text, and test name must not be empty";
    broken=$((broken + 1));
    continue;
  fi;
  if [ "${test_name}" != "python_unit_tests" ] && ! grep -q -- "^test_${test_name}() {" "${repository_directory}/test/run_all_tests.sh"; then
    echo "BROKEN ${control_id}: the suite defines no test named ${test_name}";
    broken=$((broken + 1));
    continue;
  fi;
  copy="${scratch_root}/${control_id}";
  cp -R -- "${repository_directory}" "${copy}";
  if ! python3 - "${copy}/${relative_file}" "${original}" "${replacement}" <<'PY'
import sys
path, original, replacement = sys.argv[1], sys.argv[2], sys.argv[3]
import re
def decode(value):
    value = value.replace("\\n", "\n")
    return re.sub(r"\\x([0-9a-fA-F]{2})", lambda match: chr(int(match.group(1), 16)), value)
original = decode(original)
replacement = decode(replacement)
text = open(path).read()
count = text.count(original)
if count != 1:
    print("matches " + str(count) + " times, need exactly 1")
    sys.exit(1)
open(path, "w").write(text.replace(original, replacement))
PY
  then
    echo "BROKEN ${control_id}: replacement did not apply in ${relative_file}";
    broken=$((broken + 1));
    rm -rf -- "${copy}";
    continue;
  fi;
  # The test's own scratch files go under this control's directory, so
  # anything it leaves running after a time-out can be found and stopped.
  control_temporary="${copy}.tmp";
  mkdir -- "${control_temporary}" || { echo "BROKEN ${control_id}: cannot create ${control_temporary}"; broken=$((broken + 1)); rm -rf -- "${copy}"; continue; };
  started_clock="$(date +%H:%M:%S%:z)";
  started_seconds="$(date +%s)";
  TMPDIR="${control_temporary}" TEST_ONLY="${test_name}" timeout --kill-after=10 "${limit_seconds}" bash "${copy}/test/run_all_tests.sh" >/dev/null 2>&1 </dev/null;
  test_status=$?;
  elapsed="$(( $(date +%s) - started_seconds ))";
  case "${test_status}" in
    0)
      echo "MISSED ${control_id}: ${test_name} still passes with the defect (started ${started_clock}, ${elapsed} s)";
      missed=$((missed + 1));
      ;;
    1)
      echo "caught ${control_id} by ${test_name} (started ${started_clock}, ${elapsed} s)";
      caught=$((caught + 1));
      ;;
    124|137)
      echo "BROKEN ${control_id}: ${test_name} ran past ${limit_seconds} s and was stopped, so it proves nothing (started ${started_clock})";
      broken=$((broken + 1));
      pkill -KILL -f -- "${control_temporary}/" 2>/dev/null;
      ;;
    *)
      echo "BROKEN ${control_id}: ${test_name} ended with exit ${test_status}, not a failed test, so it proves nothing (started ${started_clock}, ${elapsed} s)";
      broken=$((broken + 1));
      ;;
  esac;
  rm -rf -- "${copy}" "${control_temporary}";
done < "${controls_file}";

rm -rf -- "${scratch_root}";
total=$((caught + missed + broken));
echo "== ${caught} of ${total} defects caught by a named test; ${missed} missed; ${broken} did not apply ==";
if [ "${total}" -eq 0 ]; then
  # A run that checked nothing never reports success.
  echo "NOTHING CHECKED: the control list holds no defects";
  exit 2;
fi;
if [ "${missed}" -ne 0 ] || [ "${broken}" -ne 0 ]; then
  exit 1;
fi;
exit 0;
