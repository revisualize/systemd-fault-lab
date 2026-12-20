# systemd-fault-lab module

A lab module for the Disposable Linux Lab Starter (`lab.sh`). It runs a small
service, the **apprentice**, and the dependency it draws on, the
**wellspring**, as systemd user units. You break them one fault at a time,
diagnose each from evidence, recover, and prove the recovery held.

## The five questions

| Question | Answer |
|---|---|
| Objective | Inject one fault into a systemd user service, diagnose it from captured evidence alone, recover it, and pass `scripts/scry.sh` |
| May change | `configuration/apprentice.environment` (inside this module); `apprentice.service`, `wellspring.service`, and `apprentice.service.d/` in `${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/` (removed by `scripts/teardown.sh` when they carry the lab's marker line; any other file of the same name is reported and left); listeners on 127.0.0.1:8770 and 127.0.0.1:8771, and 127.0.0.1:8779 while F5 is active (stopped by `scripts/teardown.sh`) |
| Must not change | Nothing outside this host; no listener beyond 127.0.0.1; no unit is ever enabled; no system unit; no root for the module's scripts or pages; the module installs no package itself (the starter's staging step may, with the privilege it asks for) |
| Success | `SCRY_CHECKS=5 SCRY_INTERVAL=15 bash scripts/scry.sh` prints `CLEAR` and exits 0 |
| Procedure | One recovery procedure per fault, written on the template from Your First Runbook |

It needs `python3` (3.7 or newer), `curl`, and `ss` (from `iproute2`) and a systemd user
manager.

## Getting it into the lab

`lab.sh` only knows modules it created, so create the module first and then
copy these files into it. Staging the three tools records them as needed by
this module; if they are already installed, teardown never purges them.

```sh
bash lab.sh module new apprentice-lab;
cp -R /path/to/systemd-fault-lab/module/. "${LAB_HOME:-${HOME}/disposable-lab}/modules/apprentice-lab/";
bash lab.sh stage apprentice-lab python3 curl iproute2;
bash lab.sh stage apprentice-lab python3 curl iproute2 --apply;
cd "${LAB_HOME:-${HOME}/disposable-lab}/modules/apprentice-lab";
```

The module's runtime records (`state/baseline/`, `state/active_fault`,
`state/fault_history.log`) sit beside lab.sh's own package records in
`state/` and never touch them.

## The cycle

```sh
bash scripts/setup.sh;                # start both units, record the baseline
bash scripts/check.sh;                # PASS before any fault
bash scripts/fault.sh inject F1;      # or: inject --blind
bash scripts/evidence.sh;             # capture before you touch anything
# diagnose from evidence/<time>/, then recover by hand
SCRY_CHECKS=5 SCRY_INTERVAL=15 bash scripts/scry.sh;  # CLEAR only when every check held
bash scripts/teardown.sh;             # lab.sh teardown also runs this
```

`bash scripts/fault.sh reset` is the instructor's way back. Before it
writes anything, it checks the configuration, both unit files, the unit and
configuration directories, and the drop-in directory and file: each
directory must be one this account can search and write; the configuration
and each unit file must be absent or a regular file with one name, never a
link; each unit file that exists must carry the lab's marker; the drop-in
directory must be absent or a directory (never a link) this account can
list, holding nothing but the lab's marked drop-in file, itself a regular
file with one name and never a link. A refusal from
these checks changes nothing, not even an evidence bundle. The
configuration has no marker, because F1 changes its contents, so a regular
file there is restored whatever it holds. Then reset captures evidence; if
that fails, the bundle may be incomplete, but reset stops before changing
the configuration, unit files, or units. Then it restores every file from
the baseline (a unit file made read-only is replaced), removes the lab's drop-in file and its directory, reloads,
starts the wellspring if it is not running, restarts the apprentice so it
reads the restored files, and runs `scry.sh`.

## The scripts

| Script | Changes | Exit status |
|---|---|---|
| `setup.sh` | Writes the configuration and two unit files, starts both units, records `state/baseline/`. Refuses to run over an existing setup, on a file system that does not keep the configuration's mode, or when the health transfer fails; fails if the baseline cannot be written | 0 healthy; 1 refused or failed; 2 cannot check a precondition |
| `check.sh` | Nothing. Runs the same file, definition, unit, listener, and health checks as `scry.sh`, once | 0 only when every check passed; a check that cannot run fails |
| `fault.sh` | Injects one fault, only into a lab that passes `check.sh`, and refuses while one is on record; reports an injection as failed partway when a step that should succeed (F4's stop, F5's restart) fails | 0 done; 1 refused or failed; 2 usage |
| `evidence.sh` | Writes one new directory under `evidence/`, never reusing one, readable by you only; each command's file ends with its exit status, and a failed find adds its status to `metadata.txt` | 0 every file written; 1 the directory or a file could not be written |
| `scry.sh` | On a pass with a fault active, removes the active fault and records the clearance, and says `CLEAR` only when both worked; if the record cannot be written it tries to put the fault back, and says so if that fails too; with no fault active, records nothing | 0 clear; 1 not clear; 2 cannot check |
| `teardown.sh` | Captures an evidence bundle while the units still exist (a failed capture is reported and teardown carries on); stops each unit only when it was loaded from the lab's own marked unit file; names and skips a stopped unit whose file is gone or that was loaded from another file, which does not change the exit status; leaves any other running or failed unit and reports it with exit 1; removes the unit files and drop-in that carry the lab's marker line, reporting any other; clears failed state; checks ports 8770 and 8771 are free, and exits 1 while any process, the lab's or not, still listens on either. Safe to run twice (test `teardown_twice_clean`); while anything it reported with exit 1 is still there, each run exits 1 again | 0 torn down; 1 stopped because something could not be checked or undone |

## The faults

| ID | Layer | What changes |
|---|---|---|
| F1 | Configuration | One value in `configuration/apprentice.environment` |
| F2 | Access | The mode of `configuration/apprentice.environment` |
| F3 | Unit definition | The apprentice's unit file |
| F4 | Dependency | One unit is stopped |
| F5 | Effective definition | A drop-in is added to the apprentice's unit |

What each fault looks like, and how to recover from it, is in the recovery
procedures. The list above says what changes, not what you will see.

## What scry.sh requires

A recovery counts only when all of these hold at each of five checks, 15
seconds apart:

1. The configuration and both unit files match the baseline: checksums
   and the configuration file's mode. Neither unit has a drop-in
   directory, in the unit directory or the manager's runtime directory.
2. systemd runs the lab's own definitions: each unit loaded from the lab's
   unit file, with no drop-in and no edit waiting for a reload, and no
   `APPRENTICE_` setting in the user manager's environment.
3. Both units are active and running and listen on 127.0.0.1 only, each
   port held by its own unit's main process, and nothing listens on TCP
   port 8779, the port only F5 uses.
4. The health check answers `200 apprentice-ok`, and `curl` reports the
   transfer complete.
5. Neither unit's main process ID nor its restart counter moved from the values
   read just before the first check.

A query that fails or leaves out the property asked for, a readiness
look that fails, a `curl` that fails on this host rather than at the
service, a fault record other than the three lines `fault.sh` writes (a
fault ID, a real UTC time, the blind setting, byte for byte), or a
baseline missing a value makes `scry.sh` say `CANNOT CHECK`, never `CLEAR`. A health request
the service refuses, times out, or cuts short fails the check. The lab's
configuration and unit files must be regular files, not links. The
checks are samples: a change that comes and goes between two of them is
not seen. Before its first check, `scry.sh` makes up to 10 attempts, a
second apart, to see both ports listening, because systemd counts a
`Type=simple` service as started before the program has bound its port.

The verifier counts checks, not clock time: it sleeps between checks and
compares process IDs, restart counters, files, and listeners, so a clock
step during the window does not change its result. The recovery pages
read the journal from a recorded start time, so a clock stepped backwards
after that time can leave a line out of what they read.

What `scry.sh` ends with, and what to do next:

| Last line | Exit | Meaning | Next |
|---|---|---|---|
| `CLEAR: <fault> recovered and verified ...` | 0 | Every check passed; the fault is off record and the clearance is in `state/fault_history.log` | Nothing further for this fault: the lab held at each check, which are samples (below) |
| `CLEAR: no fault was active ...` | 0 | Every check passed and nothing was on record | Nothing |
| `NOT CLEAR: the lab did not hold at every check` | 1 | At least one check failed: a file, a loaded definition, a unit, a listener, or the health reply was not as the baseline needs; the `FAIL` lines above say what | Keep recovering, then run it again |
| `CANNOT CHECK ...` | 2 | The verifier could not look (a query, `curl` on this host, the fault record, or the baseline); nothing was cleared | Fix what the line names, then run it again |
| A refusal before any check (running as root, a missing command, no user manager) | 2 | The verifier did not start checking; the line says why; nothing was cleared | Fix that, then run it again |

So a widened file mode, a drop-in emptied instead of removed, a drop-in
removed without a reload, or an apprentice started by hand in a terminal
does not count as a recovery, even where the health check answers. A
hand-started apprentice does not count because the unit itself has to be
the one running and holding the port.
