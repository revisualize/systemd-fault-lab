#!/usr/bin/env bash
#
# setup.sh: install and start the apprentice and the wellspring as systemd
# user units, then record the baseline every fault is measured against.
# Revision: 4
# Updated:  2026-12
#
# Changes, and what undoes each (teardown.sh):
#   configuration/apprentice.environment (mode 600)          removed with the module
#   ~/.config/systemd/user/apprentice.service  removed by teardown.sh
#   ~/.config/systemd/user/wellspring.service  removed by teardown.sh
#   listeners on 127.0.0.1:8770 and :8771      stopped by teardown.sh
#   state/baseline/                            removed with the module
#
# Refuses to run twice over an existing setup. Exit 0 set up and healthy;
# 1 refused or failed (it says which); 2 a precondition could not be checked.

set -u;

# shellcheck source=library.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/library.sh";

# 1. Preconditions. Nothing changes until every one holds.
require_not_root || exit 1;
require_commands systemctl python3 curl sha256sum stat sed awk || exit 2;
require_user_manager || exit 2;

if ! printf '%s' "${module_directory}" | grep -Eq '^/[A-Za-z0-9/._-]+$'; then
  say "module path has characters a unit file cannot carry safely: ${module_directory}";
  exit 1;
fi;
# state/ itself is made by lab.sh module new, with its package records;
# only a baseline inside it means this module was already set up.
for existing in "${apprentice_unit_file}" "${wellspring_unit_file}" "${apprentice_dropin_directory}" "${baseline_directory}"; do
  if [ -e "${existing}" ]; then
    say "already exists: ${existing}; run teardown.sh first";
    exit 1;
  fi;
done;
for port in "${apprentice_port}" "${wellspring_port}"; do
  listeners="$(listen_lines "${port}")";
  listen_status=$?;
  if [ "${listen_status}" -ne 0 ]; then
    say "cannot check port ${port}: ss is missing or failed (install iproute2)";
    exit 2;
  fi;
  if [ -n "${listeners}" ]; then
    say "port ${port} is already in use: ${listeners}";
    exit 1;
  fi;
done;

# 2. Configuration, from the baseline the faults never touch.
if ! install -m "${configuration_mode}" -- "${configuration_baseline_source}" "${configuration_file}"; then
  say "could not write ${configuration_file}";
  exit 1;
fi;
# F2 depends on the file system keeping a file's mode. Some do not (a
# Windows drive under WSL2 without the metadata option reports 777 whatever
# chmod asked for), and the baseline would then record the wrong mode.
actual_mode="$(mode_of "${configuration_file}")";
if [ "${actual_mode}" != "${configuration_mode}" ]; then
  say "this file system does not keep file modes (asked for ${configuration_mode}, got ${actual_mode:-nothing}); put the lab on the distribution's own file system, not a Windows drive";
  rm -f -- "${configuration_file}";
  exit 1;
fi;

# 3. Unit files, with this module's absolute path filled in.
# Record each directory this creates outside the module, outermost first,
# so teardown.sh can remove it again.
missing_directories="";
probe_directory="${unit_directory}";
while [ ! -e "${probe_directory}" ]; do
  missing_directories="${probe_directory}
${missing_directories}";
  probe_directory="$(dirname -- "${probe_directory}")";
done;
mkdir -p -- "${unit_directory}" || exit 1;
if [ -n "${missing_directories}" ]; then
  mkdir -p -- "${state_directory}" || exit 1;
  printf '%s' "${missing_directories}" >> "${created_directories_file}" || { say "could not record the directories it created in ${created_directories_file}"; exit 1; };
fi;
for name in apprentice wellspring; do
  template="${module_directory}/units/${name}.service.template";
  target="${unit_directory}/${name}.service";
  if ! sed "s|@MODULE_DIRECTORY@|${module_directory}|g" -- "${template}" > "${target}"; then
    say "could not write ${target}";
    exit 1;
  fi;
done;

# 4. Static check before the manager loads anything.
if command -v systemd-analyze >/dev/null 2>&1; then
  if ! systemd-analyze verify --user "${wellspring_unit_file}" "${apprentice_unit_file}"; then
    say "systemd-analyze verify reported a problem with the new units; run teardown.sh";
    exit 1;
  fi;
fi;

# 5. Load and start, wellspring first. Started, never enabled.
systemctl --user daemon-reload || exit 1;
if ! systemctl --user start "${wellspring_unit}"; then
  say "wellspring did not start; see: journalctl --user -u ${wellspring_unit}";
  exit 1;
fi;
if ! systemctl --user start "${apprentice_unit}"; then
  say "apprentice did not start; see: journalctl --user -u ${apprentice_unit}";
  exit 1;
fi;

# 6. Wait for the first healthy reply: up to ten attempts a second apart,
# each with curl's 3-second limit. A transfer curl reports as failed is not
# a healthy reply, whatever it printed.
reply="";
reply_status=1;
for attempt in 1 2 3 4 5 6 7 8 9 10; do
  reply="$(health_reply)";
  reply_status=$?;
  if [ "${reply_status}" -eq 0 ] && [ "${reply}" = "200 ${health_body}" ]; then
    break;
  fi;
  sleep 1;
done;
if [ "${reply_status}" -ne 0 ] || [ "${reply}" != "200 ${health_body}" ]; then
  say "not healthy after ${attempt} attempt(s); last reply: ${reply} (curl exit ${reply_status})";
  exit 1;
fi;

# 7. Record the baseline: file checksums and the configuration file's mode.
mkdir -p -- "${baseline_directory}" || exit 1;
cp -- "${configuration_file}" "${baseline_directory}/apprentice.environment" || exit 1;
cp -- "${apprentice_unit_file}" "${baseline_directory}/${apprentice_unit}" || exit 1;
cp -- "${wellspring_unit_file}" "${baseline_directory}/${wellspring_unit}" || exit 1;
{
  echo "configuration_sha256=$(sha256_of "${configuration_file}")";
  echo "configuration_mode=$(mode_of "${configuration_file}")";
  echo "apprentice_unit_sha256=$(sha256_of "${apprentice_unit_file}")";
  echo "wellspring_unit_sha256=$(sha256_of "${wellspring_unit_file}")";
  echo "recorded_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)";
} > "${baseline_directory}/baseline.txt" || { say "could not write ${baseline_directory}/baseline.txt; run teardown.sh"; exit 1; };
# A written baseline can still hold an empty value (a checksum that could
# not be read), so check it the way the verifier will before saying so.
if ! findings="$(baseline_findings)"; then
  say "the baseline in ${baseline_directory} cannot be used: ${findings:-no reason given}; run teardown.sh";
  exit 1;
fi;

say "set up: ${apprentice_unit} and ${wellspring_unit} running, ${health_url} answers ${health_body}";
say "baseline recorded in ${baseline_directory}";
exit 0;
