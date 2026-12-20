<!--
  Runbook:   RB-APPRENTICE-F5
  Project:   systemd-fault-lab
  Template:  the runbook template from Your First Runbook
             (https://revisualized.com/articles/your-first-runbook); its
             section numbers are kept.
  Shared:    Section 4 is word for word the same on every RB-APPRENTICE
             page; the test suite fails if it drifts.
  Comment:   This header comment is not part of the runbook.
-->

# RB-APPRENTICE-F5

```text
RB-APPRENTICE-F5  Remove the lab's drop-in from apprentice.service

Owner:         lab owner (role); service owner: lab owner
Status:        Designing, page revision 8; last tested by someone
               other than the author: not yet
Next review:   2027-06-19, or after any change to
               apprentice.py, wellspring.py, the unit templates, the
               baseline configuration, or a lab script the page calls or
               that those scripts use (check.sh, fault.sh, scry.sh,
               evidence.sh, library.sh)
Lives at:      systemd-fault-lab repository, runbooks/RB-APPRENTICE-F5.md
               (the authoritative copy); the project page links here by ID
Applies to:    apprentice.service (systemd user unit) in the apprentice-lab module,
               disposable-lab distribution, systemd-fault-lab
               repository
Out of scope:  a drop-in this lab did not write (escalate); a
               configuration value rejected (RB-APPRENTICE-F1); a
               configuration file that cannot be read (RB-APPRENTICE-F2);
               the apprentice unit file (RB-APPRENTICE-F3); wellspring not
               answering (RB-APPRENTICE-F4); an APPRENTICE_ setting in the
               user manager's environment (escalate); any service outside
               this lab

1. Objective
apprentice.service is active and running on 127.0.0.1:8770 with no
drop-in loaded or present in the lab's drop-in directory, and
scripts/scry.sh, run with five checks 15 seconds apart, prints a CLEAR
line.

2. Trigger
scripts/check.sh prints "FAIL drop-in: ... apprentice.service.d exists;
the baseline has none" and "FAIL listeners: nothing listens on port
8770".

3. Authority and prerequisites
- Who may run this without asking, and what needs approval: lab only.
  The lab owner may run every step without asking; nothing here needs
  approval. Never run it on a host that is not a lab.
- Access needed, check by check: your own user, no sudo anywhere. E1 and
  E4 read files in the module; E2 and E6 to E8 ask your user manager
  (systemctl --user); E3 reads your user journal (journalctl --user); E5
  talks to 127.0.0.1. Sections 6 and 8 reach the same places as the same
  user. In the October 2026 run the user was in the adm group and a
  per-user journal file existed, so which of the two allowed the journal
  read is not established. Without journal access, journalctl prints a
  notice E3 does not describe, so E3 failed.
- The shell: bash, with errexit off. E1, E3, E5, E8, and V3 print exit
  statuses, three of them read from bash's PIPESTATUS. With errexit on,
  a check whose command exits nonzero on purpose (diff finding a
  difference in E1, grep finding nothing in E3 and E8, curl refused in
  E5, grep counting 0 in V3) ends the shell before its status line
  prints. Check it before section 4:
    [[ -o errexit ]] && echo "errexit on" || echo "errexit off";
  Prints: one line. Normal: "errexit off". If it prints "errexit on",
  run set +o errexit; and check again. Use one shell, start to finish.
  In a new shell, run this check first; section 8 says which two printed
  lines to paste into it.
- What the action does to work in progress, and how to confirm it: the
  apprentice and the wellspring hold no application work in progress and
  write no application data. Starting either writes journal lines and
  changes unit state, which is what section 8 reads.
- Where to record commands and output: paste each command and its output
  into the module's evidence/log.md.

4. Evidence (read-only; run all of it before deciding, unless a stop applies)
A check ran without an error when it printed each line its text says
it always prints, every other line it printed is one its text
describes, and its result as a whole, exit statuses included, is one
listed there. An abnormal result is a finding. Anything else, a
missing line included: Branch C.
The checks below show the known cause this page fixes is present.
Change lines and a "Permission denied" line from E1, refusal lines from
E3, and APPRENTICE_ lines from E8 are findings. A line such as "No such
file", "Failed to parse", "No journal files were found", or a "Hint:"
line is none of those, so that check failed: Branch C.
First set the module directory and the time the fault went on record
(fault.sh writes it when it injects). If either line prints nothing:
Branch C. Keep the module_directory='...' line; a new shell needs it.
    module_directory="${LAB_HOME:-${HOME}/disposable-lab}/modules/apprentice-lab"; [ -d "${module_directory}/state/baseline" ] && echo "module_directory='${module_directory}'";
    Prints: one line, module_directory='...', or nothing.
    fault_time="$(sed -n 's/^injected_utc=//p' -- "${module_directory}/state/active_fault" | sed 's/T/ /; s/Z$/ UTC/')" && [ -n "${fault_time}" ] && echo "fault on record since ${fault_time}";
    Prints: one line, "fault on record since" and a UTC time, or nothing.
E1  Configuration against its baseline
    diff -- "${module_directory}/state/baseline/apprentice.environment" "${module_directory}/configuration/apprentice.environment"; echo "diff exit $?";
    Prints: "diff exit" and its status, always last. Change lines,
    or one line ending "Permission denied", can come before it.
    Normal: only "diff exit 0".  Abnormal: change lines, then "diff exit
    1"; or the configuration cannot be read: one line ending
    "configuration/apprentice.environment: Permission denied", then "diff exit 2". Any
    other "diff exit 2" means diff could not compare: an error.
E2  Apprentice state and exit status
    systemctl --user show apprentice.service --property=ActiveState,SubState,Result,ExecMainStatus;
    Prints: four lines, always: ActiveState=, SubState=, Result=, and
    ExecMainStatus=, each with its value.
    Normal: ActiveState=active, SubState=running, Result=success,
    ExecMainStatus=0.  Abnormal: the same four properties, other values.
E3  What the apprentice said when it refused to start, since the fault
    went on record
    journalctl --user --unit=apprentice.service --since="${fault_time}" --no-pager --output=cat | grep '^apprentice: refusing to start: '; echo "journalctl exit ${PIPESTATUS[0]}, grep exit ${PIPESTATUS[1]}";
    Prints: "journalctl exit" and "grep exit" with their statuses, always
    last. Refusal lines, each starting "apprentice: refusing to start: ",
    can come before it.
    Normal: only "journalctl exit 0, grep exit 1" (grep exit 1 means it
    found no refusal).  Abnormal: refusal lines, then "journalctl exit 0,
    grep exit 0". Any other exit status is an error.
E4  Configuration file mode
    stat -c '%a' -- "${module_directory}/configuration/apprentice.environment";
    Prints: one line, always: the mode in octal.
    Normal: 600.  Abnormal: one other mode, such as 200.
E5  Wellspring answers its health check with HTTP status 200
    curl --silent --show-error --max-time 3 --write-out 'http status %{http_code}\n' http://127.0.0.1:8771/health; echo "curl exit $?";
    Prints: "http status" with a code, then "curl exit" with its status,
    always the last two lines. Before them: the body the wellspring
    sent, or one "curl: (N)" line.
    Normal: "wellspring-ok", "http status 200", "curl exit 0".
    Abnormal: any other body or http status, then "curl exit 0"; or the
    wellspring not answering: a "curl: (7)" or "curl: (28)" line, then
    "http status 000" and "curl exit 7" or "curl exit 28". Any other curl
    exit status is an error.
E6  Drop-ins loaded on either unit, or in this lab's drop-in directories
    systemctl --user show apprentice.service --property=DropInPaths; systemctl --user show wellspring.service --property=DropInPaths; for directory in "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user" "${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/systemd/user"; do for unit in apprentice wellspring; do if [ -e "${directory}/${unit}.service.d" ] || [ -L "${directory}/${unit}.service.d" ]; then echo "drop-in directory present: ${directory}/${unit}.service.d"; fi; done; done;
    Prints: two lines starting "DropInPaths=", the apprentice's then the
    wellspring's, always first; "drop-in directory present:" lines, each
    naming a directory, can follow.
    Normal: two "DropInPaths=" lines with nothing after either, and no
    other line.
    Abnormal: any path after either, or any "drop-in directory present:"
    line.
E7  The loaded apprentice unit comes from the file this lab writes, matches
    its baseline, and needs no reload
    fragment_path="$(systemctl --user show apprentice.service --property=FragmentPath --value)"; echo "FragmentPath=${fragment_path}"; [ "${fragment_path}" = "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/apprentice.service" ] || echo "not the file this lab writes"; cmp -- "${module_directory}/state/baseline/apprentice.service" "${fragment_path}" && systemctl --user show apprentice.service --property=NeedDaemonReload;
    Prints: one line starting "FragmentPath=", always first; "not the
    file this lab writes" can follow; then one cmp line or one
    "NeedDaemonReload=" line, always last.
    Normal: "FragmentPath=" with a path ending
    "/systemd/user/apprentice.service", then "NeedDaemonReload=no".
    Abnormal: "not the file this lab writes"; a cmp line saying "differ",
    or "EOF on" when one file is shorter; or "NeedDaemonReload=yes".
E8  APPRENTICE_ settings in the user manager's environment
    systemctl --user show-environment | grep '^APPRENTICE_'; echo "systemctl exit ${PIPESTATUS[0]}, grep exit ${PIPESTATUS[1]}";
    Prints: "systemctl exit" and "grep exit" with their statuses,
    always last. APPRENTICE_ lines can come before it.
    Normal: only "systemctl exit 0, grep exit 1".  Abnormal: APPRENTICE_
    lines, then "systemctl exit 0, grep exit 0". Any other exit status is
    an error.

5. Decision path
Branch A: the lab's drop-in overrides the apprentice
  If every check ran without an error,
    and E6's first line names exactly one path: the directory of E7's
      FragmentPath, then "apprentice.service.d/50-lab-override.conf";
      its second line is "DropInPaths=" with nothing after it; and its
      one other line is "drop-in directory present: " then that same
      directory, ending "apprentice.service.d",
    and E2 shows ActiveState=active, SubState=running, Result=success,
      ExecMainStatus=0 (it runs; the drop-in sets its port),
    and E1 shows only "diff exit 0", E3 shows only "journalctl exit 0,
      grep exit 1", and E4 shows 600,
    and E5 shows wellspring-ok with http status 200, E7 shows its Normal
      lines,
    and E8 shows no APPRENTICE_ line,
    then go to section 6.
Branch B: a different or larger change
  Otherwise, if every check ran without an error,
    and at least one of these holds:
      E1 shows change lines, then "diff exit 1" (see RB-APPRENTICE-F1);
      E1 shows the configuration cannot be read (see RB-APPRENTICE-F2);
      E4 shows a mode other than 600 (see RB-APPRENTICE-F2);
      E7 shows another file, a difference, or NeedDaemonReload=yes
        (see RB-APPRENTICE-F3);
      E5 shows anything but wellspring-ok with http status 200
        (see RB-APPRENTICE-F4);
      E8 shows an APPRENTICE_ line;
    then escalate with E1 to E8. Make no change.
Branch C: anything else
  Otherwise, escalate with the evidence collected. Make no change. This
  includes E6 naming any other drop-in path or more than one, a drop-in
  on the wellspring, or any other drop-in directory, and E2 showing the
  apprentice failed.
Stop at any point if a step would need sudo, or would change a unit or
file outside this lab's module and its two user units; escalate with
what you have.

6. Action (Branch A only)
One remedy: confirm the drop-in is the lab's, remove it and its
directory, reload so systemd forgets it, then restart the unit once. The
apprentice is running on the overridden port, so it needs a restart, not
a start.
Right before step 1, paste section 4's E1 to E8 again; module_directory
and fault_time still hold. If Branch A no longer holds, make no change:
escalate with both sets of output. Nothing else may change this lab
while you work: run no fault.sh, setup.sh, teardown.sh, or second copy
of this page in another shell. A lab you run alone needs no other hold.
    1. Read the drop-in before removing it:
       cat -- "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/apprentice.service.d/50-lab-override.conf";
       Check: exactly three lines: "# Created by systemd-fault-lab;
       scripts/teardown.sh removes it.", "[Service]", and "Environment=APPRENTICE_PORT=8779", exactly.
       Anything else, another port included: stop and escalate. It is not the lab's drop-in.
    2. Remove the file, then the directory:
       rm -- "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/apprentice.service.d/50-lab-override.conf" && rmdir -- "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/apprentice.service.d" && echo "drop-in removed";
       Check: only "drop-in removed". rmdir fails on a directory that
       still holds a file: stop and escalate.
    3. Reload, then confirm systemd no longer loads a drop-in:
       systemctl --user daemon-reload && systemctl --user show apprentice.service --property=DropInPaths && systemctl --user show apprentice.service --property=NeedDaemonReload;
       Check: "DropInPaths=" with nothing after it, then
       "NeedDaemonReload=no".
    4. Record the time, then request one restart:
       start_time="$(date -u '+%Y-%m-%d %H:%M:%S.%6N UTC')" && timeout --kill-after=5 20 systemctl --user restart apprentice.service && echo "restart requested; start_time='${start_time}'";
       Check: one line, such as "restart requested; start_time='2026-11-21
       03:14:08.123456 UTC'". Anything else, or no prompt after 25
       seconds: stop. A restart stops the running process first, which
       the unit allows 15 seconds, so this request waits up to 20. A
       request that timed out may still complete on its own, so do not
       request another.
Expected: the four checks above, the restart line within 25 seconds. If
a line it must print is missing, anything else prints, or it runs past
that: stop. Run only the undo section 7 gives for that failure, and none
while the action may still be running. Make no second attempt; escalate.
Skipping step 3 leaves the override loaded, and emptying the file
instead of removing it leaves the directory: the verifier rejects both.

7. Rollback
Save first: step 1's output, which holds the drop-in's three lines, and
section 4's output, already in evidence/log.md. Steps 2 and 3 are not
undone: writing those lines back to the same file, reloading, and
restarting reintroduces the fault.
Step 4's restart may be undone by the lab owner, only after a restart
request that returned and then failed section 8, and never while a
restart that timed out may still be running. Undo: systemctl --user stop
apprentice.service; then E2 shows ActiveState=inactive and
SubState=dead, which shows the undo worked. If the stop prints anything,
or E2 shows another state: stop, escalate, and say the apprentice's
state is unknown.

8. Verification
Start straight after section 6. V1 to V4 show the state from the moment
they run, not what happened in between. In a new shell, first paste the
module_directory='...' line section 4 printed, then the start_time='...'
part of the line section 6 printed, each exactly as printed.
V1  When verification begins, the apprentice has logged that it is
    listening, and the unit is up. A start request returns once the
    process starts, not once it is ready, so V1 tries up to ten times,
    a second apart, for that line before it reads the unit's state.
    ready="no"; for attempt in 1 2 3 4 5 6 7 8 9 10; do if journalctl --user --unit=apprentice.service --since="${start_time}" --no-pager --output=cat | grep -q '^apprentice: listening on 127.0.0.1:8770 '; then ready="yes"; break; fi; sleep 1; done; echo "ready=${ready} after ${attempt} check(s)"; systemctl --user show apprentice.service --property=ActiveState,SubState;
    Prints: "ready=yes after N check(s)" or "ready=no after 10 check(s)",
    then ActiveState= and SubState=, always; a "Failed to parse
    timestamp" line can come before them.
    Pass: a line starting "ready=yes", then ActiveState=active and
    SubState=running. "ready=no" means the apprentice did not report
    listening in ten attempts: stop and escalate. A "Failed to parse
    timestamp" line means start_time is empty or not a time.
    V1 does not show which process holds the port; V4 checks that.
    Limit: ten attempts with a one-second pause after each miss, so about
    10 seconds plus the time the journal takes to answer, which V1 waits
    out itself; if it is still running after a minute, stop and escalate.
    Still pending before the limit: no output yet, which is the wait
    itself; it prints only once it has its answer.
V2  No drop-in is loaded or present in the lab's drop-in directory.
    systemctl --user show apprentice.service --property=DropInPaths; if [ -e "${XDG_CONFIG_HOME:-${HOME}/.config}/systemd/user/apprentice.service.d" ]; then echo "drop-in directory present"; fi;
    Prints: one line starting "DropInPaths=", always first; "drop-in
    directory present" can follow.
    Pass: only "DropInPaths=".
    Limit: run it within 2 minutes of start_time. Still pending before
    the limit: nothing; any other result is a fail.
V3  The apprentice logged one listening line on 127.0.0.1:8770
    since the restart request. start_time was taken to the microsecond
    just before the request, so a line logged before it is not counted. 0
    means it never listened there; 2 or more means it started more than
    once. A "Failed to parse timestamp" line means start_time is empty or
    not a time.
    journalctl --user --unit=apprentice.service --since="${start_time}" --no-pager --output=cat | grep -c '^apprentice: listening on 127.0.0.1:8770 '; echo "journalctl exit ${PIPESTATUS[0]}, grep exit ${PIPESTATUS[1]}";
    Prints: the count, then "journalctl exit" and "grep exit" with
    their statuses, always; a "Failed to parse timestamp" line can
    come before them.
    Pass: "1", then "journalctl exit 0, grep exit 0", and nothing else.
    Limit: run it within 2 minutes of start_time. Still pending before
    the limit: nothing; V1 already waited for the line.
V4  The recovery holds through five checks with a 15-second pause between
    each: at every check both units keep the same process and restart
    count, the files match the baseline, both units are active, both ports
    listen on 127.0.0.1 only, each held by its own unit's process,
    nothing listens on TCP port 8779, and the health check answers.
    SCRY_CHECKS=5 SCRY_INTERVAL=15 bash "${module_directory}/scripts/scry.sh"; echo "scry exit $?";
    Prints: a first line starting "scry.sh: scrying:" that names the
    window; "scry.sh: ok" lines for the checks before the window; then
    "scry.sh: ok", "scry.sh: FAIL", or "scry.sh: CANNOT CHECK" lines for
    each check; then a line starting "scry.sh: CLEAR:",
    "scry.sh: NOT CLEAR:", or, when it cannot check, "scry.sh: CANNOT
    CHECK", which says why; and "scry exit" with its status, always
    last: 0 for CLEAR, 1 for NOT CLEAR, 2 when it cannot check.
    Pass: the first line ends "5 check(s) 15 s apart", the line before
    the last starts "scry.sh: CLEAR:", and the last line is "scry exit
    0", 60 to about 75 seconds after it starts.
    Limit: start it within 5 minutes of start_time; it ends 60 to about
    75 seconds later. Still pending before the limit: nothing; scry.sh
    watches the window itself.
A pass or a pending result counts only for a check that ran without
an error, by section 4's rule. If verification fails: stop, run only
the undo section 7 gives for that failure, make no second attempt, and
escalate.

9. Escalation
The lab owner. In a lab you run alone, that is you: write the hand-over
into evidence/log.md, then undo the staged fault with
bash "${module_directory}/scripts/fault.sh" reset, once no start request
may still be running: systemctl --user list-jobs prints "No jobs
running." reset captures an
evidence bundle first; if it cannot, it stops before changing the configuration,
the unit files, or the units.
Hand over: the time the fault went on record (state/active_fault, in
UTC), E1 to E8 output, each action tried and when in UTC (start_time,
and the sub-step a stop came at), what it changed or left unknown (a
request that timed out may still be running), and the V1 to V4
results.

10. Validation history
2026-12  Hyper-V virtual machine  author  pass
         Page revision 8, systemd 255.4 user manager, systemd as
         process 1; case staged fault F5; every command line in
         order: V1 ready, V3 1, V4 CLEAR. No page change.
2026-12  dedicated WSL2 lab distribution  author  pass
         Page revision 8, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V1 ready, V3 1, V4 CLEAR. No
         page change.
2026-12  Hyper-V virtual machine  author  pass
         Page revision 7, systemd 255.4 user manager, systemd as
         process 1; case staged fault F5; every command line in
         order: V1 ready, V3 1, V4 CLEAR. No page change.
2026-12  dedicated WSL2 lab distribution  author  pass
         Page revision 7, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V1 ready, V3 1, V4 CLEAR. Page
         revision 8: E6 reads drop-ins on both units, in the
         persistent and runtime directories; V1's pending line says no
         output yet is the wait.
2026-12  dedicated WSL2 lab distribution  author  pass
         Page revision 6, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V1 ready, V3 1, V4 CLEAR. Page
         revision 7: V4 prints the verifier's exit status; port 8779 is
         named as TCP; V1 says it does not show who holds the port. Step
         4 waits 20 seconds for the restart.
2026-12  dedicated WSL2 lab distribution  author  pass
         Page revision 5, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V1 ready, V3 1, V4 CLEAR. Page
         revision 6: V1 counts attempts rather than seconds;
         V4 names port 8779 and its CANNOT CHECK last line.
2026-12  dedicated WSL2 lab distribution  author  pass
         Page revision 4, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V1 ready, V3 1, V4 CLEAR. Page
         revision 5: V4 names the lines the verifier prints before its
         window, and the port owner it checks.
2026-12  dedicated WSL2 lab distribution  author  pass
         Page revision 3, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V1 ready, V3 1, V4 CLEAR. Page
         revision 4: Branch A and step 1 require the lab's exact drop-in
         path and port; V1 and V4 say how long they run, V4 what it
         prints when it cannot check, and the hand-over waits for any
         start request still running.
2026-12  dedicated WSL2 lab distribution  author  pass
         Page revision 2, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V1 ready, V3 1, V4 CLEAR. Page
         revision 3: recopied onto the runbook template's current form
         (errexit check, Prints lines, stop line, recheck before the
         action, undo limits, handover).
2026-12  dedicated WSL2 lab distribution  author  fail
         Page revision 1, systemd 255.4 user manager; case staged fault
         F5; every command line in order: V3 counted no listening line,
         because a restart request returns before the service listens.
         Page revision 2: V1 waits up to 10 seconds for the service's
         listening line.
2026-11  test suite  author  pass
         Page revision 1, stand-in manager; case staged fault F5 and the
         counter-scenarios its checks exist to catch; every command line
         in order. No page change.
2026-10  dedicated WSL2 lab distribution  author  partial
         No page yet, systemd 255.4 user manager; case staged fault F5;
         before this page existed: injecting F5, removing the drop-in,
         reloading, restarting, and the verifier passed, and removing
         the drop-in without a reload, or emptying it instead of
         removing it, failed the verifier, as it must. The page was
         written from this run.
```
