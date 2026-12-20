#!/usr/bin/env bash
#
# evidence.sh: capture an evidence bundle before anything is changed. Read
# only, except for the one new directory it writes.
# Revision: 5
# Updated:  2026-12
#
# Usage: bash scripts/evidence.sh [label]
#
# Writes evidence/<UTC time>[-label]/ inside the module, never overwriting:
#   environment.txt       distribution, kernel, systemd version, time, fault on record
#   health.txt            what the health check answered
#   <unit>-status.txt     systemctl --user status
#   <unit>-show.txt       the state fields a diagnosis needs
#   <unit>-effective.txt  systemctl --user cat: the unit as the manager sees it, drop-ins included
#   <unit>-journal.txt    the last 30 minutes of the unit's journal
#   unit-verify.txt       systemd-analyze verify --user on both unit files
#   metadata.txt          owner, mode, and size of the configuration, unit files, and drop-ins
#   configuration-diff.txt       the configuration file against its baseline, or why it could not be read
#   listeners.txt         every TCP listener, with your own processes named
#
# A command that fails writes its error into its file instead of stopping
# the capture: a missing answer is evidence too. Each file one command
# writes ends with that command's exit status. metadata.txt runs several
# commands: a find there that fails adds a line "[find exit status N]",
# and one that succeeds adds none. A file that could not be written is
# different: the bundle is incomplete, so the run ends with exit 1 and
# names it. The bundle is readable by you only: it holds this host's
# listeners, versions, paths, owners, modes, and the lab units' journal.
# Exit 0 every file written; 1 the directory could not be created or a
# file could not be written.

set -u;
umask 077;

# shellcheck source=library.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/library.sh";

require_not_root || exit 1;

label="${1:-}";
if [ -n "${label}" ] && ! printf '%s' "${label}" | grep -Eq '^[a-z0-9-]{1,32}$'; then
  say "label must be 1 to 32 lowercase letters, digits, or hyphens";
  exit 1;
fi;

stamp="$(date -u +%Y%m%dT%H%M%SZ)";
bundle="${evidence_root}/${stamp}${label:+-${label}}";
suffix=2;
while [ -e "${bundle}" ]; do
  bundle="${evidence_root}/${stamp}${label:+-${label}}-${suffix}";
  suffix=$((suffix + 1));
done;
# The bundle directory itself is made with plain mkdir, which refuses one
# that already exists, so two captures never share a directory.
if ! { mkdir -p -- "${evidence_root}" && mkdir -- "${bundle}"; }; then
  say "could not create ${bundle}";
  exit 1;
fi;
unwritten=0;
not_written() {
  say "could not write ${bundle}/${1}";
  unwritten=$((unwritten + 1));
}

capture() {
  # capture FILE COMMAND...: run the command, keeping stdout and stderr.
  local file="${1}";
  shift;
  {
    echo "\$ $*";
    "$@" 2>&1;
    echo "[exit status $?]";
  } > "${bundle}/${file}" || not_written "${file}";
}

{
  echo "captured_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)";
  echo "label=${label:-none}";
  echo "user=$(id -un)";
  grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release 2>&1;
  echo "kernel=$(uname -r)";
  echo "systemd=$(systemctl --version 2>&1 | head -n 1)";
  echo "wsl_distribution=${WSL_DISTRO_NAME:-not WSL}";
  echo "fault_on_record=$(active_fault || echo "unreadable record")";
} > "${bundle}/environment.txt" || not_written environment.txt;

health_line="$(health_reply)";
health_status=$?;
printf '%s %s answered: %s (curl exit %s)\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${health_url}" "${health_line}" "${health_status}" > "${bundle}/health.txt" || not_written health.txt;

for unit in "${apprentice_unit}" "${wellspring_unit}"; do
  name="${unit%.service}";
  capture "${name}-status.txt" systemctl --user status --no-pager --full "${unit}";
  capture "${name}-show.txt" systemctl --user show "${unit}" \
    --property=Id,LoadState,ActiveState,SubState,Result,ExecMainStatus,ExecMainCode,MainPID,NRestarts,FragmentPath,DropInPaths,ActiveEnterTimestamp,InactiveEnterTimestamp;
  capture "${name}-effective.txt" systemctl --user cat "${unit}";
  capture "${name}-journal.txt" journalctl --user --unit="${unit}" --since="30 minutes ago" --no-pager --output=short-iso;
done;

capture unit-verify.txt systemd-analyze verify --user "${apprentice_unit_file}" "${wellspring_unit_file}";

{
  for path in "${configuration_file}" "${apprentice_unit_file}" "${wellspring_unit_file}"; do
    stat -c '%A %U:%G %s bytes %n' -- "${path}" 2>&1;
  done;
  if [ -d "${apprentice_dropin_directory}" ]; then
    find "${apprentice_dropin_directory}" -type f -exec stat -c '%A %U:%G %s bytes %n' {} + 2>&1 || echo "[find exit status $?]";
  else
    echo "no drop-in directory at ${apprentice_dropin_directory}";
  fi;
} > "${bundle}/metadata.txt" || not_written metadata.txt;

if [ -r "${configuration_file}" ] && [ -r "${baseline_directory}/apprentice.environment" ]; then
  capture configuration-diff.txt diff -u -- "${baseline_directory}/apprentice.environment" "${configuration_file}";
else
  echo "configuration or baseline not readable by $(id -un); see metadata.txt" > "${bundle}/configuration-diff.txt" || not_written configuration-diff.txt;
fi;

# Every TCP listener, not just the lab's two ports: a service listening
# somewhere unexpected only shows up in the full list. -p names your own
# processes without root.
capture listeners.txt ss -l -n -t -p;

if [ "${unwritten}" -ne 0 ]; then
  say "STOP: evidence incomplete: ${unwritten} file(s) in ${bundle} could not be written";
  exit 1;
fi;
say "evidence written to ${bundle}";
exit 0;
