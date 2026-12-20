# systemd-fault-lab

[![ci](https://github.com/revisualize/systemd-fault-lab/actions/workflows/ci.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/ci.yml)
[![test](https://github.com/revisualize/systemd-fault-lab/actions/workflows/test.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/test.yml)
[![shellcheck](https://github.com/revisualize/systemd-fault-lab/actions/workflows/shellcheck.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/shellcheck.yml)
[![bash-compat](https://github.com/revisualize/systemd-fault-lab/actions/workflows/bash-compat.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/bash-compat.yml)
[![mutation](https://github.com/revisualize/systemd-fault-lab/actions/workflows/mutation.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/mutation.yml)
[![markdown-lint](https://github.com/revisualize/systemd-fault-lab/actions/workflows/markdown-lint.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/markdown-lint.yml)
[![links](https://github.com/revisualize/systemd-fault-lab/actions/workflows/links.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/links.yml)
[![content-policy](https://github.com/revisualize/systemd-fault-lab/actions/workflows/content-policy.yml/badge.svg)](https://github.com/revisualize/systemd-fault-lab/actions/workflows/content-policy.yml)
[![license: all rights reserved](https://img.shields.io/badge/license-all%20rights%20reserved-lightgrey)](LICENSE)

Five faults in a systemd user service, injected one at a time, each
diagnosed from evidence and recovered with a verifier that refuses a
recovery that only looks finished.

Write-up and recovery procedures: https://revisualized.com/projects/systemd-fault-lab

Status: tested in my lab. The recovery pages, RB-APPRENTICE-F1 to
RB-APPRENTICE-F5, are at Designing: the main path of each has run on a
real user manager; the undo lines have been read and checked with
ShellCheck, not run. The real-mode suite (`--real`) runs against a real
systemd user manager. It covers the five faults, their fixes, the wrong
fixes the verifier rejects, each recovery page's main path line by line,
reset, and teardown. Without `--real`, the same script runs the larger
stand-in suite, with stand-ins for systemd's tools. The real-mode suite
ran on systemd 255.4 in a WSL2 distribution made only for labs and in a
Hyper-V virtual machine running its own kernel (both Ubuntu 24.04.5); the
stand-in suite, the planted defects, and the starter path ran in the WSL2
distribution only. The project page records each run and this version's
counts, including the first December run, on which every page
failed because its checks ran before a freshly started service was
listening. Every page shares one evidence section, word for word.

## Quick start

You need a systemd user manager (`systemctl --user show-environment`
succeeds in the shell you will use) and a Linux file system that keeps
file modes. Clone the Disposable Linux Lab Starter and this repository
side by side. Run each line below on its own, as an ordinary user, and
stop at the first line that fails or prints `STOP` or a refusal. From the
starter's directory (skip `init` if your lab is already set up):

```sh
bash lab.sh init;
bash lab.sh module new apprentice-lab;
cp -R ../systemd-fault-lab/module/. "${LAB_HOME:-${HOME}/disposable-lab}/modules/apprentice-lab/";
bash lab.sh stage apprentice-lab python3 curl iproute2;
```

That `stage` line only shows the plan. Read it, then apply it; the apply
works the plan out again, so stop if it differs from what you read:

```sh
bash lab.sh stage apprentice-lab python3 curl iproute2 --apply;
cd "${LAB_HOME:-${HOME}/disposable-lab}/modules/apprentice-lab";
bash scripts/setup.sh;
bash scripts/fault.sh inject F1;
bash scripts/evidence.sh;
```

If setup's last line begins "setup.sh: already exists", a lab is already set up:
read that lab's state before you change anything. If setup stopped in any
other way, run the teardown below; it removes only what carries the lab's
marker, so it is safe even when setup wrote nothing. Run close only after
teardown exits 0. Teardown exits 1 while any process, the lab's or not,
still listens on 127.0.0.1:8770 or 127.0.0.1:8771; stop that process and
run teardown again.
Diagnose from the bundle and recover by hand from
`runbooks/RB-APPRENTICE-F1.md` in this repository. Only then run the
verifier, which prints CLEAR when the lab matched its baseline at every
check in its window and, with a fault on record, the clearance was
recorded:

```sh
SCRY_CHECKS=5 SCRY_INTERVAL=15 bash scripts/scry.sh;
```

When you are done, go back to the starter's directory and run
`bash lab.sh teardown apprentice-lab --apply`, which stops the lab's units,
removes what setup wrote outside the module (a directory that holds files
the lab did not write is left and reported), and archives and removes the
module, then
`bash lab.sh close --apply`, which removes the lab home and compares the
host with the record taken before the lab. The project page walks through
every step, the staging plan included.

## What is here

| Path | What it is |
|---|---|
| `module/` | The lab module: the apprentice and wellspring services, unit templates, the six scripts, and their shared library. Runs inside a Disposable Linux Lab Starter module directory |
| `test/run_all_tests.sh` | The test suite. Default mode uses stand-ins for `systemctl`, `ss`, `journalctl`, and `systemd-analyze`, with the real services on 127.0.0.1. `--real` runs the fault, recovery, and teardown tests on a real user manager |
| `test/run_mutation_controls.sh` | Plants 157 deliberate defects, one at a time, and requires a named test to catch each. A control whose test the suite does not define, whose run checks nothing, or whose run passes `MUTATION_TEST_SECONDS` (default 900) is reported as not applied, never as caught |
| `test/test_apprentice.py` | Unit tests for the service's own checks |
| `.github/` | The workflows behind the badges above, and the publishing-rules check they run |
| `runbooks/` | One recovery procedure per fault. The test suite runs each page's own command lines against a staged fault |

## Run the tests

As an ordinary user (root reads files whatever their mode, which hides
fault F2):

```sh
bash test/run_all_tests.sh;
bash test/run_mutation_controls.sh;
```

Expected: `== 117 passed, 0 failed ==`, then
`== 157 of 157 defects caught by a named test; 0 missed; 0 did not apply ==`.

## Boundaries

- User units only. The services, scripts, and recovery pages need no
  root; no system unit is touched and nothing is enabled. The lab needs
  python3, curl, and iproute2; staging through the lab starter installs any
  that are missing, with the privilege the starter asks for.
- Loopback only: 127.0.0.1:8770 and 127.0.0.1:8771, and 127.0.0.1:8779
  while fault F5 is active.
- Synthetic configuration and no credentials. An evidence bundle does
  record this host's TCP listeners, versions, file paths, owners, and
  modes, and the lab units' journal, so it is readable by your account only
  (and by root); look through it before you share it.
- Clock steps: the verifier counts checks, not clock time, so a clock
  step during its window does not change its result. The recovery pages
  read the journal from a recorded start time, so a clock stepped
  backwards after that time can leave a line out of what they read; a
  virtual machine that has just started may step its clock while it
  synchronizes.
- Built and tested in a lab. It describes what these faults do in this lab,
  on the systemd version stated above, and nothing beyond that.

## License

See [LICENSE](LICENSE). All rights reserved, with one permission: you may clone this repository and run its code in a lab of your own, as the project page and its recovery procedures describe.
