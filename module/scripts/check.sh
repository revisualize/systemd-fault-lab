#!/usr/bin/env bash
#
# check.sh: prove the lab is set up, healthy, and in bounds, by the same
# finders scry.sh uses, once. Read only.
# Revision: 7
# Updated:  2026-12
#
# Exit 0 only when every check passed. A check that cannot run is a failure.
# One health reply is enough here; scry.sh watches for 60 seconds.

set -u;

# shellcheck source=library.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/library.sh";

require_not_root || exit 1;
require_commands systemctl curl sha256sum stat ss awk sed grep cut tr head date wc cmp || exit 1;
require_user_manager || exit 1;

failures=0;

if ! read_fault_record; then
  say "FAIL ${fault_problem}";
  failures=$((failures + 1));
elif [ -n "${fault_id}" ]; then
  say "FAIL fault: ${fault_id} is active (bash scripts/fault.sh status)";
  failures=$((failures + 1));
fi;

findings="$(baseline_findings)";
finder_status=$?;
if [ -n "${findings}" ] || [ "${finder_status}" -ne 0 ]; then
  while IFS= read -r line; do say "FAIL ${line}"; done <<< "${findings:-the check failed (status ${finder_status})}";
  failures=$((failures + 1));
else
  say "ok   files match the baseline";
fi;

findings="$(definition_findings)";
finder_status=$?;
if [ -n "${findings}" ] || [ "${finder_status}" -ne 0 ]; then
  while IFS= read -r line; do say "FAIL ${line}"; done <<< "${findings:-definition: the check failed (status ${finder_status})}";
  failures=$((failures + 1));
else
  say "ok   systemd runs the lab's own definitions";
fi;

findings="$(unit_findings)";
finder_status=$?;
if [ -n "${findings}" ] || [ "${finder_status}" -ne 0 ]; then
  while IFS= read -r line; do say "FAIL ${line}"; done <<< "${findings:-the check failed (status ${finder_status})}";
  failures=$((failures + 1));
else
  say "ok   both units active and running";
fi;

findings="$(listener_findings)";
finder_status=$?;
if [ -n "${findings}" ] || [ "${finder_status}" -ne 0 ]; then
  while IFS= read -r line; do say "FAIL ${line}"; done <<< "${findings:-the check failed (status ${finder_status})}";
  failures=$((failures + 1));
else
  say "ok   ports ${wellspring_port} and ${apprentice_port} listen on 127.0.0.1 only, each held by its unit";
fi;

reply="$(health_reply)";
health_status=$?;
if [ "${health_status}" -ne 0 ] && ! curl_reached_service "${health_status}"; then
  say "FAIL ${health_url}: curl failed on this host (exit ${health_status}); cannot check health";
  failures=$((failures + 1));
elif [ "${health_status}" -ne 0 ]; then
  say "FAIL ${health_url}: the request failed (curl exit ${health_status}) after receiving ${reply}";
  failures=$((failures + 1));
elif [ "${reply}" = "200 ${health_body}" ]; then
  say "ok   ${health_url} answered ${reply}";
else
  say "FAIL ${health_url} answered: ${reply}";
  failures=$((failures + 1));
fi;

if [ "${failures}" -eq 0 ]; then
  say "PASS";
  exit 0;
fi;
say "${failures} check group(s) failed";
exit 1;
