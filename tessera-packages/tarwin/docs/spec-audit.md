# Tarwin specification audit

The living gap ledger between the normative specification,
[`Tarwin.md`](../../tessera/roadmap/Tarwin.md), and what main implements under
`tessera-packages/tarwin/`. One entry per specification section. Paths are
relative to `tessera-packages/tarwin/` unless they start with `tessera/`.

**Audited at main sequence 2557** (first full pass at 2180; sections 1, 4,
7, 8, 10, 23 to 25 and 29 to 36 re-read against main at 2422 to 2429;
sections 9, 11 and 12, the system-call provider boundaries of section 10
and section 18.5 re-read at 2430; the provider and preemption findings
were rechecked at 2438; sections 13 to 17, 20 and 21 were re-read clause
by clause at 2443, and the changes landed at 2431 to 2443 were folded into
sections 19 to 21, 29 and 31; those of 2444 to 2448 into sections 20 and
30; sections 5, 18, 19, 22 and 26 to 28 were re-read clause by clause at
2449, with the boundary protocols of every kernel package and the module
list of the linked kernel; the changes of 2450 and 2451 were folded into
sections 29 and 30; section 6 was re-cited at 2453; sections 7, 23 and 24
were re-read clause by clause at 2456, and the change of 2456 was folded
into sections 19 and 26; section 25 was re-read by entitlement at 2461;
sections 2 and 3 and Appendix A were re-read at 2462, sections 32, 33 and 35 row by
row at 2464, section 31 at 2465, the change of 2466 was folded into
section 30, the package layering of section 36.1 was rechecked at 2471, the change of 2467 was folded into section 19, that of 2475 into sections 30 and 34, that of 2474 into section 18, section 9 was re-read clause by clause at 2481, the aarch64 kernel image was rebuilt at 2483, the change of 2487 was folded into section 30 and that of 2486 into section 10, and the change of
2460 was folded into section 18; at 2501 the x64 kernel image was rebuilt
and the live panic probe rerun, the changes of 2499 and 2500 were folded
into sections 30 and 21, and sections 14, 15 and 17 were re-read clause by
clause; the changes of 2506, 2511, 2512 and 2516 were folded into
sections 34, 31, 21 and 26 at 2517; at 2524 section 12 was re-read clause
by clause, the changes of 2522 and 2523 were folded into sections 34 and
25, the specification gained TW-032, and the end of this file, cut off at
2505, was restored: see "Editing this file"; the changes of 2525 and 2527 were folded into
sections 16 and 31 and the call-context conformers of section 10 were
recounted at 2531; sections 8 and 11 were re-read clause by clause at
2532, which added open question 10; the changes of 2533, 2534 and 2538
were folded into sections 8, 21 and 30 at 2538; section 13 was re-read
clause by clause, caller by caller, at 2541, which added open question
11; the changes of 2543, 2545 and 2547 were folded into sections 13, 34
and 25 at 2548; at 2550 section 10 was re-read clause by clause, the
change of 2550 was folded into sections 13 and 25, which added open
question 12, and the specification gained TW-033; sections 16 and 20
were re-read clause by clause, caller by caller, at 2557, and the
change of 2553, the QoS clause of section 21.5 and the boot-critical
drivers of section 4.2 were read then; section 29 was re-read at 2573;
at 2587 the placement, direct-map and region findings of section 13 and
Appendix A were closed in `tarwin-mm` and the specification gained
TW-034, which resolved open question 11; section 1 was re-read at
2583 and the rv64 image rebuilt and booted; at 2594 the changes of 2578,
2580, 2585, 2586, 2588 and 2592 were folded into sections 21, 19, 18, 29,
12 with 26, and 34, the Devices case of the conformance guest was read
into sections 19 and 34, and the specification gained TW-035; the change of 2598 was folded into
section 29 at 2600; at 2604 sections 5 and 30 were re-read clause by
clause, the aarch64 image was rebuilt and booted, the changes of 2597
and 2604 were folded into sections 16 and Overall 1 with 4, 7, 8, 14 and
36, and at 2620 those of 2605, 2606, 2607, 2617 and 2618 into sections
23, 26, 30, 21 and 29; at 2645 sections 6, 27 and 28 were re-read clause by
clause, the changes of 2626, 2628, 2629, 2634, 2635 and 2641 were folded
into sections 21, 19, 34, 13, 36 with 32, and 6 with 29 and 30, the
dependencies of every `Package.swift` were rechecked against section
36.1, open question 15 was added, the changes of 2648, 2651, 2654, 2656, 2660 and 2662 were folded into sections 24, 34, 15, 16, 30 and 21, and the section 28.3 text of 2637, removed by the push that landed
as 2643, was restored; at 2695 section 21 was re-read clause by clause,
the change of 2693 was folded into it, open question 16 was added, and
every quotation of the specification in this file was compared with the
specification's text by script, which corrected six that did not match:
in the Overall item on recursion and in sections 14, 19, 21 (two) and
25); at 2707 section 22 was re-read clause by clause, caller by caller,
the specification gained TW-036 and TW-037, DeviceKit.md section 18.2
was corrected, and open question 17 was added (no tarwin package changed
between 2696 and 2707); the changes of 2712 and 2713 were folded into
sections 29 and 21 at 2714; at 2719 section 26 was re-read clause by
clause, caller by caller, open question 18 was added and question 9
extended, and the entries the changes of 2718 and 2719 brought to
section 12 were checked against their sources and given the sequences
they landed at; the changes of 2721 and 2732 were folded into sections
21 and 26 at 2732; the change of 2733, which wrote its own entries in
sections 13 and 20 and added "Reserved extents" to TRFS.md, was read at
2735 against sections 13.7 and 20 (see Corrections); at 2750 section
18 was re-read clause by clause, caller by caller (interrupt remapping,
the exception dispatch of the linked kernel and the crash report of a
memory error are its new entries), the changes of 2737 and 2742 were
folded into sections 34 and 28, and the entries the changes of 2722 and
2744 brought to sections 31 and 11 were checked against their sources. At
2765 section 7 was re-read for the header check, the record order and
the one call a kernel loads an image through, and the entries the
changes of 2753 (section 28, OB-060 and OB-061) and 2756 (section 19,
the GPIO family) wrote were read at 2778 against their sources and
stand as written; the aarch64 kernel image was rebuilt and booted, and
the stack-analysis failure of Overall 1 is closed (MM-198).
At 2839 section 17 was re-read clause by clause, caller by caller (two
timer tables, of which the one behind the system calls keeps neither the
clock nor the wake mark; no caller for the calibration, the leap smear or
the sleep transitions of the clocks), the specification gained TW-038,
open questions 19 to 21 were added, the changes of 2806 and 2829 were
folded into sections 19 and 21, and the entries the changes of 2800,
2814, 2816, 2819, 2826, 2832 and 2839 wrote in sections 12, 22, 24, 5
with 6, 29, 25 and 20 were read against their sources and stand as
written.
At 2904 sections 14 and 15 were re-read clause by clause, caller by
caller (no kernel source lowers a Swift allocation to the section 14.1
entries or constructs the allocator; the heap's MTE mode tags pointers
and never the memory; the sleeping locks, the sequence lock and the wait
queues of both lock families have no caller), the specification gained
TW-039, the changes of 2868, 2869, 2892, 2901, 2902 and 2903 were folded
into sections 28, 29, 34, 26, 8 and 30, and the entries the changes of
2883, 2885 and 2886 wrote in sections 10, 21 and 19 were read against
their sources and stand as written. The entry the change of 2893 wrote
was not read against its sources in this round.
At 2973 section 23 was re-read clause by clause, caller by caller (no
kernel implements the contexts of the section 23.3 calls; the creation
decision has no caller; x64 and rv64 never enter their host modes
outside tests; a reset exit is produced by nothing and no call lets a
monitor ask to see guest exceptions; the dirty ring is unreachable; the
guest-side paravirtual code has no caller; `TarwinHV` now compiles in
the kernel profile on the three targets, rebuilt here), open question 22
was added, the change of 2913 was folded into section 8, and the entries
the changes of 2893, 2915 and 2933 wrote in sections 31, 25 and 23 were
read against their sources and stand as written. The changes of 2918,
2923, 2944, 2966 and 2974 were not read in this round.
At 3028 section 24 was re-read clause by clause, caller by caller (one
function composes a machine outside the tests, on a Linux x86-64 host
over KVM, with a console and single-queue disks; the device models of
the other rows of §24.3, the virtual TPM, the balloon, the Arm machine
description, the snapshot store, the migration stream, the hot-plug
queue and the Android bridge are constructed by nothing outside their
tests; the vCPU count is not bound by the host's), open question 23 was
added, the changes of 2918, 2966, 2974, 2983, 3008 and 3009 were folded
into sections 29, 26, 21, 30 with Overall 1 and 4, and 19 (the panic
path is now composed in the linked kernel), and the entries the changes
of 2923, 2944, 2975, 3010, 3012 and 3014 wrote in sections 16, 19, 25,
11, 26 and 12 were read against their sources and stand as written.
At 3564 section 33 was re-read
clause by clause, caller by caller (the kernel's train is a source
constant the build's train argument does not reach; the linked kernel
accepts a boot block of its own train only, with no list of the 52
trains anywhere; `TARWIN-CHANGES.md` holds 221 zero bytes since 3010),
open question 24 was added, the changes of 3033, 3034, 3037, 3064,
3081, 3086, 3087, 3088, 3100 and 3106 were folded into sections 11, 29,
16, 30, 27, 21, 6 with 34 and Overall 1, and 19 (section 30.3 has
operations; tarboot's UEFI application enters the composed kernel under
an enforcing Secure Boot on aarch64; an ACPI `Thermal` driver exists),
and the entries the changes of 3050, 3074, 3077 and 3115 wrote in
sections 20, 5 with 6, 31 and 15, and the change of 3552 in sections 7
and 25, were read against their sources and stand as written.
At 3607 section 9 was re-read clause by clause, caller by caller (the
kernel call context now creates jobs, processes, threads, events,
channels, ports, device slots and fences as objects and checks the
`Launch` and `DeviceRoot` resources, but no source constructs the
resource registry or gives it to the task space; the observer set and
the in-flight operation set of `tarwin-object` are constructed by
nothing, the observers in use are those of `tarwin-ipc`, and
`Object.waitAsync` has no context in the kernel call context; the five
object types without a creator are unchanged), the changes of 3575 and
3578 were folded into sections 17 and 29, the record of section 33
rule 6 was brought up to date (the zero bytes of `TARWIN-CHANGES.md`
went with the change of 3605), and the entries the changes of 3581 and
3605 wrote in sections 21 and 26 were read against their sources and
stand as written.
At 3633 sections 25 and 27 were re-read clause by clause, caller by
caller (section 25: the eight entitlement decisions of `tarwin-security`
still have no caller, `Process.create` now takes the executable's signed
entitlements from a machine boundary only a test implements, the linked
kernel's stack-protector failure is now the `TARWIN-P0003` panic, and no
object type or call exists for the keys of section 25.7 or the
attestation of section 25.6; section 27: nothing changed), open question
25 was added, the changes of 3610 and 3621 were folded into sections
34 with 19 and 19 (the PCI harness found an access past a function's
configuration space in `probePciFunction`), the entry the change of
3639 wrote in section 28 was read against its sources and stands, and
every
quotation of the specification in this file was again compared with the
specification's text by script, which corrected five that did not match
(sections 23, 24 and 27 (two) and open question 24).
At 3717 the changes of 3636, 3683, 3706 and 3707 were folded into
sections 17, 30, 33 and 20 with 31 (a timer object keeps its clock and
its wake mark, with no kernel that reports a sleep to the table; the
train-based restore runs under the recovery session; a train manifest
is signed only with a change log that records it; `TRFSKernel` holds
`Node`, `File` and `Watch` objects, with no conformer of the namespace
or file call contexts), the entries the changes of 3637, 3665, 3677,
3691 and 3717 wrote in sections 19, 34, 14, 24 and 26 were read against
their sources and stand as written (the sequence in the heading of the
last was corrected), the table of boundary protocols, read at 2449, was
made again by script (226 protocols, 90 with no conformer outside host
tests and tools), the decision records were counted against §1.4 rule 1
(176 decisions are only in package files, four identifiers are used
twice), and the specification gained TW-040 (`Watch` in sections 20.4
and 20.5).
At 3778 section 12, last re-read at 2524, was re-read clause by clause,
caller by caller (no kernel composition runs the scheduler; the linked
aarch64 image, built here, is not compiled for general registers only,
which is recorded in sections 8 and 12; open question 26 was added: no
call makes a work interval or sets a thread's relative priority or
slice), and the PR-046 entry the change of 3765 wrote in section 27 was
read against its sources and stands as written.
At 4111 the changes of 3859, 3886, 3950, 3982, 3985, 3999, 4021, 4029,
4047 and 4087 were folded into sections 34, 5, 21, 33, 30, 20, 19, 12,
9 and 19 (read, tests not run: each adds a mechanism with
its tests and none is constructed by a kernel composition; the name
and file calls and `Object.waitAsync` now have a conformer over the
kernel call context), and the entries other changes wrote in sections
6, 13, 19, 23 and 24 (BO-070, AX-054 with AR-063, DV-099, LT-025 to
LT-028, VM-047) were read
against their sources and stand, one sentence of the DV-099 entry
corrected.
At 4185 the entries the changes of 4132 and 4178 wrote in sections 22
and 14 (GP-050, GP-051, MM-201) were read against their sources and
stand as written.
At 4230 section 11, last re-read at 2532, was re-read clause by clause,
caller by caller (no source holds an exception channel for a thread, a
process or a job, and nothing outside the tests calls the delivery of
section 11.4, makes its message or its backtrace, or looks a trap
address up in `.tirtrap`; no source ends a process as crashed or for
memory; no kernel composition constructs the task space; the gaps of
sections 11.1 to 11.3 are unchanged), open question 27 was added, and
the entry the change of 4197 wrote in section 31 (LT-029) was read
against its sources and stands, its sequence corrected, and the change
of 4227 was folded into section 20 (ST-062, the file cache's indexes).
At 4254 section 10, last re-read at 2550, was re-read clause by clause,
caller by caller (the linked kernel's exception dispatch panics on a
system call; no source outside tests and probes conforms to `CallMachine`
or to any of its seven refinements; of the thirty-eight context protocols
of the `tarwin-syscall` providers, twenty-one now have a conformer in a
package source, four only in the hosted kernel and thirteen none; five
groups of calls have two providers, and the two for `Random.fill` take
different argument words; the range, termination, copy, time-page and
ring gaps of 2550 are unchanged), and the change of 4236 was folded into
section 5 (AH-046, sealed storage in the hosted TPM).
At 4400 section 16, last re-read at 2557, was re-read clause by clause,
caller by caller (the linked kernel compiles the three portable modules
of `tarwin-ipc` and imports none; `tarwin-ipc/kernel`, which holds the
native channel, port, service and timer spaces, and the kernel call
context are not among its modules; no source outside the tests
constructs any of those spaces or conforms to `PortCallMachine`,
`ServiceCallMachine` or `TimerCallMachine`; the per-thread message area
is kernel memory, so a direct call is copied twice; no source calls
LibTessera's RIDL request transport), open question 28 was added, and
the changes of 4286, 4299, 4349, 4354 and 4399 were folded into sections
19, 17, 34 with 21, 23 with 18, and 28 (PD-062 and PD-063, IP-073,
FZ-021, AH-047, OB-063 to OB-066; `TimerSpaceTests` run here, 13
passed; the others read, tests not run).
At 4484 section 20, last re-read at 2557, was re-read clause by clause,
caller by caller (no driver states a zoned device or an atomic-write
unit, and each registers one queue; the kernel's only issuer of block
commands issues reads, writes and flushes; the Background share is
measured over the device's whole history, so Background work that ran
alone is then held for seven times its blocks of foreground work,
measured here; the kernel side of the file-system ring issues reads and
writes of an open file only and caches nothing; the linked kernel
imports neither `TarwinBlock` nor `TRFS`), the specification gained
TW-041, the changes of 4433, 4444, 4477 and 4482 were folded into
sections 29, 30, 19, and 32 with 34 (UP-040; PN-051 and PN-052; PD-064
and PD-065; AC-037 to AC-039; read, tests not run), and the entries the
changes of 4449, 4451 and 4480 wrote in sections 11, 21 and 7 were
checked for the sources they cite, which exist; they were not read
clause by clause in this round. The push that landed as 4449 cut this
file: see "Editing this file".
At 4581 section 31, last re-read at 2465, was re-read row by row,
caller by caller, with the enforcement ledger it cites (no source
outside the package's own tests and benchmark imports
`LibTesseraNative`, so no process of any image runs on it; the linked
kernel has none of the call contexts behind its rows; the generation
the per-thread random generators are checked against has no publisher
and no reader outside tests; no source makes a `Stream`, `WakeLock` or
`Presence` object), the specification gained TW-042 (the generation
page, sections 10.4 and 31), the changes of 4490 and 4542 were folded
into sections 19, and 5 with 28 (DV-100, `FirmwareTests` run here, 9
passed; AH-048, read, tests not run), and the entries the changes of
4510, 4533 and 4559 wrote in sections 17, 22 and 31 (TS-126 to TS-129,
GP-052, LT-030) were checked for the sources they cite, which exist;
the "Still open" sentence of section 19.2 was brought up to date with
GP-052.
At 4705 section 19, last re-read at 2449, was re-read clause by clause,
caller by caller (no source constructs the configuration write filter
or produces the table of writable registers it admits writes from, and
enumeration records the place of no ATS, PRI or PASID capability; on
aarch64 the `device` cache policy is Device-nGnRnE and Device-nGnRE is
what `uncached` selects; no call makes a peer-to-peer mapping or binds
a PASID, and their mechanisms have no caller; no kernel source makes
the shared memory of a device ring; nothing in the kernel finds a
hot-plug event; the restart coordinator has no caller, and what runs at
a driver's death is the device space's revocation, which keeps and
resubmits nothing; the enumeration defect of FZ-019 is still present;
`DeviceSpaceTests`, `MmioRangeTests`, `DmaTests` and `InterruptTests`
run here, 37 passed), open question 29 was added, the changes of 4635
and 4639 were folded into sections 21 and 30 (NET-053; PN-053, the
recovery program; read, tests not run), the entries the changes of 4600
and 4613 wrote in sections 24, and 5 with 6 (VM-048, BO-071) were
checked for the sources they cite, which exist, and the change of 4665
changes a test of `libtessera` only.
At 4824 section 13, last re-read at 2541, was re-read clause by clause,
caller by caller (the hosted kernel is the one composition that answers
the memory system calls, over decision records only: a successful
`Memory.map` reaches no translation of the task, file-backed mappings
fail closed, and its context draws no placement entropy, so a `map` or
`reserve` with `hint` 0 fails; the hosted kernel's pressure source
passes `HostedPressureAddressSpace` an argument and reads a member the
library does not have, and nothing calls its pressure service outside a
test; the hosted footprint is computed by the kernel composition and
not by `processFootprint`; the linked kernel builds the direct map,
the startup ranges and the stacks and stops there: no fault entry, no
pressure thread, no swap, and no step write-protects the page tables
that map code; `PageFaultEntryTests`, `PressureThreadTests`,
`KernelAddressSpaceTests` and `MemoryCallTests` run here, 27 and 54
passed), the change of 4770 was folded into section 21 (NET-054; read,
tests not run), and the entry the change of 4808 wrote in section 17
(TS-130) was checked for the sources it cites, which exist.
At 4842 section 29, last re-read at 2573, was re-read clause by clause,
caller by caller (no kernel composition compiles `TarwinUpdate` and no
program is the update service; a delta is applied only to the snapshot
it was built on, the inactive slot does not hold the previous train
after an update by reboot, the mismatch is found after the download
and the update path has no whole image, which §29.1 did not rule on
and now does, TW-043, open question 30; no process is bound to a
snapshot; the soft-reboot collaborators conform only in the benchmark
and the linked kernels read the handoff without the train history;
`SystemVolumeTests` and `SupersedeTests` run here, 19 tests passed).
No change to `tessera-packages/tarwin` by another request landed
between 4824 and 4842.
At 4943 section 30, last re-read at 2604, was re-read clause by clause,
caller by caller (the linked kernel panics for a kernel fault, the
bootstrap's closing assertion and a stack-protector failure and for no
other cause of §30.1; nothing outside the tests and the probes arms a
watchdog, drives a lockup detector or holds the table of
system-critical services, and no process exit reaches that table; the
rv64 port has no forced stop of its own; §30.1 had the loss of a
system-critical process panic while §30.2 rule 3 has it restarted, now
reconciled, TW-044, open question 31; no test of the section was run
here: the machine had 2 GiB of memory free), the changes of 4873, 4942
and 4862 were folded into sections 28, 16 with 9 and 10, and 34
(OB-067; IP-074; the x64 and rv64 kernel compositions refused by their
stack-depth check), and the entries the changes of 4859 and 4910 wrote
in sections 20 and 26 (ST-063; PW-080 to PW-085) were checked for the
sources they cite, which exist. The change of 4975 (PN-054), on main
when the workspace was synced to 5014, is noted in section 30.
At 5046 section 18, last re-read at 2750, was re-read clause by clause,
caller by caller (the linked kernel now panics on every exception it
does not resume, where it halted at 2750; the native device space has
the delivery, completion and vector allocation of §18.2, with no
interrupt handler that calls the delivery and no machine that supplies
its interrupt hardware; main has two ways an interrupt reaches a
driver's port, which §18.2 rule 1 did not choose between and now does,
TW-045; the remapping, wired-MSI, live-edit, user-fault, machine-check
and page-retirement gaps of 2750 are unchanged; no test was run here:
the machine had 1 GiB of memory available), and the changes of 4957,
4961 and 5006 were folded into sections 19 with 22, 21 and 25 (DV-101;
NET-055; AH-049; read, tests not run). No other change to
`tessera-packages/tarwin` landed between 4975 and 5099; the entry the
change of 5100 wrote in section 22 (GP-053) was checked for the sources
it cites, which exist.
At 5156 section 8, last re-read at 2532, was re-read clause by clause,
caller by caller (the aarch64 kernel image was rebuilt: it passes its
stack-depth check, and 15 of its compiled functions still use
floating-point or vector registers with no bracket; no source marks a
function for floating point and the three ports' save and restore
brackets have no caller; seven more modules declare contexts and no
gate checks them; kcore's per-CPU storage type is named by no
source outside kcore; the placed kernel stacks have shadow-stack storage
that nothing maps or enables; the image was not booted: the machine's
QEMU is 6.2), the change of 5115 was folded into section 19 (PD-066 to
PD-070, the HID sensor hub driver; read, tests not run), and the
entries the changes of 5128 and 5156 wrote in sections 20 and 24
(ST-064; VM-049) were checked for the sources they cite, which exist.
No other change to `tessera-packages/tarwin` landed between 5100 and
5156.
At 5259 the changes of 5177, 5206 and 5216 were folded into sections
13, 23 and 34 (MM-202 to MM-205, the user page table, which nothing
composes; the hosted machine's device assignment, which no hypervisor
source calls; AC-040, the System calls suite on target, 14 of 176 calls
served; read, tests not run), and the entries the changes of 5170 and
5244 wrote in sections 5 and 26 (BO-072; PW-086 to PW-088) were found
in place. No other change to `tessera-packages/tarwin` landed between
5156 and 5259.
At 5284 section 17, last re-read at 2839, was re-read clause by clause,
caller by caller, and the change of 5274 was folded into sections 6, 8,
12, 17 and 18 and Overall 1 (IM-026 to IM-032: the linked kernel's
scheduler stage, with the boot processor's clock, local timer, run
queue, kernel threads and timer preemption; the first `SystemClocks`
and the first programmed deadline timer of a linked kernel, with no
second reference, no timer object and one processor; the end-to-end
boot harness reads the new stage word as unknown; read, nothing run:
the aarch64 image build started here did not finish in the round). The
entry the change of 5269 wrote in section 7 (LD-135) was found in
place; the change of 5270 touched only `tarwin-syscall/decisions.md`.
No other change to `tessera-packages/tarwin` or
`tessera/build/tarwin-kernel` landed between 5259 and 5284.
At 5363 section 5, last re-read at 2604, was re-read clause by clause
(the right column of §5.1's table, "Used when present", was read
feature by feature for the first time: FRED, TDX and SEV-SNP are named
by no source, FEAT_NV2, FEAT_RME and Smmtt are decoded and used by
nothing, LASS and APX are named and neither decoded nor enabled; the
hosted kernel answers `System.info`; §5.1's exception named section
12.8, which says nothing of features, and now names 12.6), and the
changes of 5294, 5296, 5319, 5302 and 5338 were folded into sections
19, 10, 9, 34 and 5 (DV-102 and DV-103, whose rows the push that landed
as 5338 removed from `decisions.md`: see "Editing this file";
`RestartTests` run here, 14 tests passed; AH-050, IP-075, FZ-023 and
AH-051 read, tests not run). The entries the changes of 5287, 5301 and
5311 wrote in sections 9 with 10 and 31, 17 and 26 (EX-156; TS-131;
PW-089 and PW-090) were found in place. No other change to
`tessera-packages/tarwin` or `tessera/build/tarwin-kernel` landed
between 5285 and 5363.
At 5495 section 4, last re-read at 2557, was re-read clause by
clause (the two columns of §4.2's table row by row and the three rules
of §4.3; `drivers/` holds 26 packages, none for Wi-Fi, Bluetooth,
cellular, cameras or NPUs; the three §4.2 gaps of 2557, CRB and
firmware TPMs, the secure element's mailbox and UEFI runtime services,
were searched for again and stand; the linked kernel now reaches its
scheduler stage, so the entry's "only the page allocator is started"
is superseded), and the changes of 5390 and 5432 were folded into
sections 29 and 5 (UP-041, `DeviceQuiesceTests` run here, 9 tests
passed, which added open question 33; AH-052, read, tests not run; the entropy instruction of each
of the three ISAs and the hosted one are called by no source outside
their own packages' tests). The entries the changes of 5419, 5420,
5442, 5471 and 5492 wrote in sections 20, 19, 6, 23 and 7 (ST-065;
PD-071; BO-073 and BO-074; HV-029; LD-136) were found in place. The push that landed
as 5442 put nine rows back into `decisions.md` (BO-070, BO-073,
BO-074, IP-071, NET-050, NET-051, ST-061, UP-039, VM-047, compared by
script between 5441 and 5442); every row identifier the file had at
5363 is there at 5495, and DV-102 and DV-103 are still absent. No
other change to `tessera-packages/tarwin` or
`tessera/build/tarwin-kernel` landed between 5364 and 5495.
At 5516 section 6, last re-read at 2645, was re-read clause by clause,
caller by caller (the rv64 kernel image was rebuilt: it links and
passes its stack-depth check, where `conformance/e2e/boundaries.tsv`
still records every rv64 boot of the composed kernel as unbuildable;
it was not booted: the machine's QEMU is 6.2; every `tarboot`
application passes no allowed kernel option and no flag, so §6.3's
"kernel options allowed by the image's signature" has a mechanism and
nothing to give it; of the five security bits of the boot information
block `tarboot` writes Secure Boot, and developer mode on SoC chains
only; the linked kernel reads eight of the block's fields and none of
the slot, the security state, the event log, the options or the panic
record; the raw payload reads no key combination; nothing draws a boot
splash), the specification gained TW-046 (the protected variable holds
"the slot state", not a second "boot configuration") and §6.6's
paragraph on the block was brought into agreement with Appendix A.1,
and open question 34 was added. No change to
`tessera-packages/tarwin` or `tessera/build/tarwin-kernel` landed
between 5496 and 5516. The changes of 5535 (UP-042), 5602 (PW-091 to
PW-094) and 5622 (AH-053) were folded into sections 29, 26 and 23 at
5636; those of 5580 (the target probe's job calls, with the gap of
section 11.5 it found), 5616 (AX-055, AR-064) and 5620 (DV-104) wrote
their own entries in sections 34, 18 and 19, and 5567 (VM-050) its
own in section 24, read in place and left as they are; 5610 (FZ-024,
the `tvmm-block` fuzz target) changes no status.
At 5653 section 7, last re-read clause by clause at 2456, was re-read
clause by clause, caller by caller (of the five steps of §7.2 a native
kernel has callers for none: the admission of steps 1 and 2 is called by
`tarboot`, for the boot set, and by the on-target cases; the dependency
plan, the TLS layout, the registration of trap and unwind tables, the
initializer plan and the per-train image cache are called by nothing
outside `tarwin-loader`; the hosted kernel admits an image by comparing
its train note with two literal trains; `tarboot`'s copy of the image
checks has fallen behind the loader's in three places), the
specification gained TW-047 (§7.1 rule 4 names `.tirload`), and open
question 35 was added. No change to `tessera-packages/tarwin` or
`tessera/build/tarwin-kernel` landed between 5637 and 5653.
At 5719 section 28, last re-read at 2645, was re-read clause by clause,
caller by caller (the linked kernel now writes the panic record of
§28.4 rule 2 to the reserved RAM region, with the panic cause where the
tail of the kernel log belongs, no trace tail and no firmware store;
its image kind is the constant `.release`; the hosted kernel answers
`Log.write` into a ring of its own, not `KernelLog`'s; `KernelObserver`,
the counters, the debugger stub, the crash report and the collection of
a panic record at the next boot are still called by nothing but tests
and the conformance guest), and open question 36 was added (§28.2's
user trace events "without system calls" against the six trace calls of
the call table). The changes of 5684 (OB-068, `trace.debug-dump`), 5696
(PN-055), 5700 (NET-056) and 5664 were folded into sections 28 with 34,
30, 21 and 34 (read; the dump case needs QEMU 8.2 and the machine's is
6.2, so it was not run; its host test was run without a capture and
skips). The entries the changes of 5715 (MM-208 to MM-211) and 5718
(VM-051) wrote in sections 13 and 24 were found in place; "since this
request" in the first is the change of 5715. The rows of `decisions.md`
were compared by script between 5712 and 5719: none was lost, and
MM-208 to MM-211 and VM-051 were added. No other change to
`tessera-packages/tarwin` or `tessera/build/tarwin-kernel` landed
between 5654 and 5719.
At 5751 section 21, last re-read at 2695, was re-read clause by clause,
caller by caller (read; no test was run for it). New: nothing selects
a congestion-control law, so every connection made through the calls
is BBRv3 and none negotiates accurate ECN or L4S; a datagram larger
than the route's MTU leaves as several UDP datagrams, neither
fragmented nor refused. Standing: one composition, the hosted kernel
with its frames looped back, constructs the stack; no endpoint
operation goes through a port ring; no send there is without copy; no
buffer is registered in advance; the policy and tunnel functions have
no caller and LibTessera section 15 no call for them. Open questions
37 (what `tessera.network.local` allows, where Tarwin.md and
LibTessera disagree) and 38 (the calls of the `Network` resource, of
tunnel endpoints and of the choice of control law) were added. The
change of 5736 (UP-043) was folded into section 29 (read,
`TrainEditionTests` run, 9 tests passed) and open question 30 was
brought up to it. The entry the change of 5740 (GP-054) wrote in
section 22 was found in place. The changes of 5790 (AA-059) and 5905
(IP-076) landed while this was written and are not folded, except for
what 5905 does not carry (section 21.2); the rows of `decisions.md`
were not compared this round. No other change to
`tessera-packages/tarwin` landed between 5720 and 5751.
At 5955 the change of 5905 (IP-076) was folded into sections 10 and
16 (read; `RingChannelTests` and `RingChannelBenchmarkTests` run, 10
tests passed): `Channel.write` and `Channel.read` records of a port's
ring are carried out by the native port context, with the calls'
errors, in submission order. Standing: nothing composes that context
outside its tests, `Channel.call` records and the pass of a dedicated
polling CPU have no native carrier. The entries the changes of 5790
(AA-059), 5809 (LT-031, LT-032) and 5949 (LD-137) wrote in sections 13,
31, 7 and 25 were found in place. The rows of `decisions.md` were
compared by script between 5751 and 5955: none was lost, and AA-059,
IP-076, LD-137, LT-031 and LT-032 were added. No other change to
`tessera-packages/tarwin` or `tessera/build/tarwin-kernel` landed
between 5752 and 5955.
At 6045 section 22, last re-read at 2707, was re-read clause by clause,
caller by caller (read; `DoorbellSpaceTests`, `FenceSpaceTests` and
`DeviceMemorySpaceTests` of `tarwin-gpu/gpu-kernel` run, 48 tests
passed). New: neither kernel names a type of section 22 (the linked
kernel lists `TarwinGPU` among its modules and uses nothing of it; the
hosted kernel does not have it), and the on-target System calls suite
serves none of the three calls; the trusted facts of a system-memory
binding (§22.1 rule 1) are built only by the conformance guest and the
tests, not by the device registry; the GPU charge of rule 2 reaches the
job tree's footprint and no reader of a process's footprint, since the
only function that sums a GPU term has no caller; shared-virtual GPU
address spaces (rule 3) are joined to the device's PASIDs and the memory
manager's bindings (GP-056) and constructed by tests alone; no source of
Ember makes a shared event a `Fence`. Standing: two native contexts for
`MmioRange.grantDoorbell`, no call that creates a fence or describes
device-local memory (open question 17), `gpu.doorbell-revocation` on
aarch64 and rv64, not x64 (GP-057). The specification gained TW-048 (§22.3: the mapping is
never executable, and the grant is refused where write-only cannot be
enforced). The change of 6044 (IM-032 extended to rv64) was folded into
section 8. The entries the changes of 5969 (TS-132) and 6016 (AC-041)
wrote in sections 17 and 34 were found in place. The rows of
`decisions.md` were compared by script between 5955 and 6045: none was
lost, and AC-041 and TS-132 were added. No other change to
`tessera-packages/tarwin` or `tessera/build/tarwin-kernel` landed
between 5956 and 6045.
At 6174 sections 14 and 15, both last re-read at 2904, were re-read
clause by clause, caller by caller (the allocator entries are still
called by tests only and the linked kernel is still built with
`-no-allocations`; the on-target Allocator cases and a guest conformer
of the pressure machine are recorded; §14.5 does not say which job the
kernel's own allocations are charged to, open question 39; the lock
table's sleeping locks, the wait queue and lock-order validation are
still named by no kernel composition, while the interrupt-masking spin
lock now runs on target in the conformance guest and `WaitDonation` has
a second user in `tarwin-gpu`). The change of 6075 (AH-054, the hosted
machine's PCI Express hierarchy) was folded into section 19. The entry
the change of 6099 (BO-075) wrote in section 6 was found in place. The
rows of `decisions.md` were compared by script between 6045 and 6174:
none was lost, and AH-054 and BO-075 were added. No other change to
`tessera-packages/tarwin` or `tessera/build/tarwin-kernel` landed
between 6046 and 6174.
At 6370 section 26, last re-read at 2719, was re-read clause by
clause, caller by caller (no gap closed; new observations: no target
port programs a cluster frequency, no source enters a system suspend
state on a target, no network driver takes a wake pattern, and
`TarwinPower` is linked into the kernel and imported by none of its
sources). The changes of 6201 (IP-077, the call space), 6210 (ten
host-suite entries), 6213 (NET-057, the datagram receive forms), 6253
(LibTessera's timers over the kernel timer space), 6268 (DV-106, the
classifier of PCI configuration registers, which closes the defect of
FZ-019 and puts DV-102 and DV-103 back), 6289 (AH-055 and AH-056, the
hosted machine's confidential guests and nested virtualization) and
6358 (UP-044, the stop of every process) were folded into sections
16, 34, 21, 31, 19, 23 and 29. The entries the changes of 6187
(LD-138, section 7), 6198 (PD-072, section 19) and 6310 (MM-212 to
MM-214, section 13) wrote were found in place. The rows of
`decisions.md` were compared by script between 6174 and 6370: none
was lost and fourteen were added (AH-055, AH-056, DV-102, DV-103,
DV-106, IP-077, LD-138, MM-212, MM-213, MM-214, NET-057, PD-072,
UP-043, UP-044); section 38 was recounted.
At 6511 the changes of 6381 (FZ-025, the `tvmm-nat` fuzz target and
its two open findings), 6400 (NET-058, the datagram send side), 6421
(PD-073 to PD-077, the USB serial class driver and the `Serial`
family) and 6440 (PW-095 and PW-096, the x64 idle ports that wait for
an interrupt, which close the x64 gap of PW-094) were folded into
sections 34 with 24, 21, 19 and 26; `HaltIdleProbe` was run here on
QEMU 6.2 and passed emulated and under hardware virtualization. The
entries the changes of 6402 (LD-139, section 7), 6413 (ST-066, section
20), 6444 (BO-076, section 6), 6445 (GP-055, section 22) and 6466
(HV-030 and VM-052, sections 23 and 24) wrote were found in place. A
copy of this file in the audit's workspace still held the section 24.2
CPUs gap that 6466 closed; it was replaced with main's before anything
was written (see "Editing this file"). The rows of `decisions.md` were
compared by script between 6370 and 6511: none was lost and thirteen
were added (BO-076, FZ-025, GP-055, HV-030, LD-139, NET-058, PD-073 to
PD-077, ST-066, VM-052); the host-suite registry did not change, and
section 38 was recounted.
At 6700 section 23, last re-read at 2973, was re-read clause by
clause, caller by caller (no kernel runs a guest; new: the x64 feature
word of HV-030, the `TARWIN-H0001` sites, LibTessera's test kernel as
a fifth conformer of the call contexts, and the VMX machine monitor as
the first caller of the architecture package's VMX entry routine).
`vmxRunPathExitBenchmark` was run here for the first time (three runs,
passed; its figures are in section 23.8 and are of nested
virtualization). **New gap:** `TarwinHV` no longer compiles with
`-no-allocations` since HV-030 (Overall 1, section 8). The changes of
6529 (the e2e run gives no verdict once its tree went away), 6618
(AH-057, the hosted firmware error store) and 6642 (PR-047, compiled
probes entered in the conformance guest) were folded into sections 34,
28 and 27 with 34. The entry the change of 6678 (LT-033) wrote in
section 31 was found in place. The rows of `decisions.md` were
compared by script between 6511 and 6700: none was lost, AH-057 and
LT-033 were added, and section 38 was recounted. Two runs started here
gave no verdict: `conformance/check-probes-guest.sh` and
`tarwin-hv/check-profile.sh` waited on the machine's compiler queue
until the workspace's file system went away under them ("Transport
endpoint is not connected"), which is the case the change of 6529
describes. At 7069 the eighteen changes that landed between 6701 and 7059 while
the round of 6700 was written were taken up. Folded: 6720 (AA-060,
aarch64 per-CPU variables through kcore's type) and 6790 (AA-061, the
kernel link compiled for general-purpose registers) into section 8;
6763 (AX-056, the x64 halt and port-read idle waits) into section 26
with 34; 6809 (PD-078, the USB control time limit), 7059 (PD-079 to
PD-083, the USB audio class driver and the `Audio` family) and 6879
(AH-058, the hosted machine's firmware device tree) into section 19;
6867 (UP-045, the soft-reboot arrival check) into section 29; 6986
(IP-078, asynchronous `Channel.call`) into section 16; 7025 (the e2e
record) into section 34. The entries the changes of 6701 (NET-059,
NET-060, section 21 with 31), 6754 (VM-053, section 24), 6802 and
6824 (BO-077, BO-078, section 6), 6848 (LD-140, section 7), 6873
(TS-133 to TS-135, section 12), 6896 (DV-107, section 19), 6948
(GP-056, section 22) and 6985 (PW-097 to PW-100, section 26) wrote
were found in place, and every file path they cite was resolved by
script; their statements were not re-read against the sources. The
aarch64 kernel image was built here at 7069
(`TARWIN_KERNEL_PARTIAL=1`): it links without `TarwinHV`,
`TarwinHVCalls` and `TarwinNet`, passes the new register gate and the
stack-depth check. **Closed:** the §8.1 rule 2 gap of 3778 for the
aarch64 image. **New gaps:** two unlinked implementations of the x64
halt and port-read idle (section 26), and the aarch64 kernel stopping
one stage earlier under UEFI than with a device tree (section 34).
The rows of `decisions.md` were compared by script between 6700 and
7069: none was lost and 76 were added, 52 of them the mirror of
`tarwin-power/decisions.md`; section 38 was recounted. Not run here:
any package's host tests, any probe, the e2e record, the x64 and rv64
images. At 7266 the eight changes that landed between 7070 and 7266
were taken up. Folded: 7073 and 7146 (NET-061, the VPN route table
and tunnel ring; NET-062, a stream's untransmitted payload) into
section 21; 7088 (PW-101 to PW-104, per-CPU energy accounting on the
dispatch path) into section 26; 7118 (PD-084, the ACPI Time and Alarm
device as a `RealTimeClock`) into section 19; 7133 (FZ-026, the
migration fuzz target) into sections 24 and 34; 7244 (the fuzzer's
`pci-config` finding closed) into section 34; 7253 (AX-057 and AR-065,
x64 and rv64 per-CPU sections over kcore's type) into section 8. The
entry the change of 7169 (LT-034, LT-035) wrote in section 31 was read
against its sources and stands. Run here: `EnergyRunBookTests` and
`EnergyAccountingMachineTests` of `tarwin-power` (9 tests passed);
`TunnelRouteTableTests`, `TunnelRingTests` and `TcpOutputRingTests`
of `tarwin-net` (19 tests passed).
Not run: every other test, probe and image build. At the start of
the round the workspace held, as an unpushed difference, the file
without the section 31 entry of 7169 (a sync had kept the older
lines); main's lines were taken before writing, as "Editing this
file" says. The rows of `decisions.md` were compared by script
between 7069 and 7266: none was lost and 12 were added; section 38
was recounted. No other change to `tessera-packages/tarwin`,
`tessera/build/tarwin-kernel` or `tessera/roadmap` landed between
7070 and 7266.
At 7347 the three changes that landed between 7267 and 7347 were
taken up. Folded: 7292 (the USB audio class driver as a DeviceKit
driver) into section 19; 7341 (AH-059, UEFI runtime services on the
hosted machine) into section 4. The entry the change of 7301 (DV-108,
DV-109) wrote in section 19 was not read against its sources. None of
the tests of these three changes was run here. `decisions.md` has
1,947 distinct identifiers: the 1,944 of 7266 and AH-059, DV-108 and
DV-109.
At 7358 no change to `tessera-packages/tarwin`,
`tessera/build/tarwin-kernel` or `tessera/roadmap` had landed since
7347 (the eleven changes of 7348 to 7358 are in other packages). The
entry the change of 7301 (DV-108, DV-109) wrote in section 19 was read
against its sources and stands; its tests were run here
(`DeviceKitMatchingTests` and `FirmwareBoardTreeTests` of
`tarwin-device`, 14 tests passed, the three board trees dumped from the
QEMU installed here, none skipped). DeviceKit.md Appendix A.2 gained
the rule DV-109 had to choose (DK-D14, see Corrections). Section 24,
last re-read at 3028, was re-read clause by clause, caller by caller:
three statements of its entry were out of date and are corrected
there; no status changes. Not run: every test of `tvmm`.
At 7431 the five changes that landed between 7359 and 7431 were
taken up. Folded: 7425 (UP-046, the mounted system snapshots of a live
activation over TRFS) into section 29, with its tests run
(`LiveSystemImagesTests` of `tarwin-update`, 9 tests passed). The
entries their own changes wrote were read against the sources and
stand: 7376 (ST-067) in section 20, 7382 (AC-042, EX-163) in section
34, 7384 (LD-141) in section 7 and 7415 (LT-036) in section 31; their
tests were not run here. `decisions.md` has 1,952 distinct
identifiers: the 1,947 of 7347 and ST-067, AC-042, LD-141, LT-036 and
UP-046; EX-163 is a row of `tarwin-syscall/decisions.md` only.
At 7531 the three changes that landed between 7432 and 7531 were
taken up (the other 97 are in other packages; none touched
`tessera/build/tarwin-kernel` or `tessera/roadmap`). Folded: 7515 (the
System calls guest composes the port, signal-observer and timer calls;
46 calls pass under each key) into section 34. The entries their own
changes wrote were read against the sources: 7434 (TS-136, TS-137,
`TarwinSchedKernel`) in section 12, which stands and gained four
findings on sections 12.7, 12.8 and 12.9, with its tests run here
(`KernelSchedulerTests` and `KernelSchedulerBenchmarks`, 14 tests
passed); 7473 (VM-054, virtio-vsock) in section 24, which stands with
one quotation corrected. Not run: `sched-kernel/check-embedded.sh`,
every test of `tvmm`, the System calls guest. `decisions.md` has 1,955
distinct identifiers: the 1,952 of 7431 and TS-136, TS-137 and VM-054
(compared by script, none lost).

At 7724 the eight changes that landed between 7532 and 7724 were taken
up (the other 185 are in other packages). Folded, because they wrote
no entry here: 7551 (AH-060, ACPI tables of a hosted machine) into
section 5; 7561 (NET-063, `TcpFlightRing`) into section 21; 7582
(FZ-027, the fuzz target `tvmm-fs` and its two open findings) into
sections 24 and 34; 7622 (IP-079, queued channel bytes charged to the
writer) into section 16; 7672 (DV-110, DV-111, `TarwinDeviceMemory`)
into section 19; 7714 (seven host-suite entries) into section 34. The
entries their own changes wrote were read against the sources: 7535
(MM-215, MM-216, `KernelHeap`) in section 14, which stands and gained
one finding on section 14.4's guard pages; 7691 (ST-068) in section
20, which stands; that change also added seven lines to
`tessera/roadmap/TRFS.md` (sections on the anchor and the swap
extent), which agree with what it implements. Run here:
`FirmwareACPITests` (11 passed) and `TcpFlightRingTests` (4 passed; see
section 21). Not run: the tests of `KernelHeap`, `tvmm-fs`, the
channel accounts, `TarwinDeviceMemory` and `TRFSBlock`.
`decisions.md` has 1,962 distinct identifiers; the push that landed as
7582 removed the rows LT-034 and LT-035, which main still lacks (see
"Editing this file" and section 38).

At 7798 the four changes that landed between 7725 and 7798 were taken
up (the other 70 are in other packages). Folded, because they wrote no
entry here: 7770 (UP-047, the next kernel image admitted and installed
by the running kernel) into section 29; 7775 (PD-085 to PD-088,
`drivers/usb-bluetooth` and the `Bluetooth` family) into sections 19
and 34. The entries their own changes wrote were read against the
sources: 7753 (LD-142, `ProcessImageSet`) in section 7, which stands;
7774 (DV-112, `VtdInterruptRemapping`) in section 18, which stands
with its sequence corrected (it said 7680). The specification gained
TW-049 (sections 7.5, 7.6 and 29.3: at a soft reboot the running
kernel does for the next kernel image what `tarboot` does at a boot).
Run here: `SoftRebootKernelTests` (7 tests passed), `ProcessImageSetTests` and `ProcessImageSetBenchmarkTests` (16 passed), `VtdInterruptTests` (14 passed). Not
run: the tests of `drivers/usb-bluetooth`. `decisions.md` has 1,968
distinct identifiers, none of the 1,962 of 7724 lost; LT-034 and
LT-035 are still missing (section 38).

At 7912 the five changes that landed between 7799 and 7912 were taken
up (the other 108 are in other packages, and 7912 is this file's own).
Folded, because they wrote no entry here: 7840 (a vsock stream closed
by the host with bytes unread) into section 24; 7856 (AH-061, the
hosted machine's SoC secure element) into section 5; 7877 (OB-069 to
OB-072, the debugger stub's processors, stop board, serial line and
its run under LLDB) into sections 28 and 34; 7890 (NET-064,
`TcpPath`) into section 21. The entry its own change wrote was read
against the sources: 7857 (VM-055, guest RAM past the x64 device
window) in section 24, which stands. Run here: `SecureElementTests`
(15 passed), `TcpPathTests` (12 passed), the stop, remote and
transport tests of `tarwin-trace/debug-image` (26 passed);
`check-stop-guest.sh` was not run to a result (section 28). Not run:
the tests of `tvmm`.
`decisions.md` has 1,971 distinct identifiers, none of the 1,968 of
7798 lost.

At 8116 the eleven changes that landed between 7913 and 8116 were taken
up (the other 193 are in other packages). Folded, because they wrote no
entry here: 7913 and 8086 (MM-217, the kernel's half of a user root and
the rv64 and x64 user-translation probes) into sections 13 and 34; 7934
(the `preempt-probe` and `panic-probe` boots of `conformance/e2e`) into
section 34; 7945 (DV-113, `AmdViInterruptTable`) and 8057 (DV-114, the
requester identifiers of I/O APIC and HPET) into section 18; 8109
(AH-062, the hosted machine's performance request registers) into
section 26. The entries their own changes wrote were found in place and
read: 7923 (AA-062, kernel guarded control stacks) in section 8, 7946
(GP-057, `gpu.doorbell-revocation` on rv64) in section 22, 7968 (LT-037,
`ThreadTraceRing`) in the LibTessera entry and open question 36, 8015
(VM-056, seqpacket sockets) in section 24, 8061 (ST-069, the writable
FAT server) in section 20. Run here: the `AmdViInterrupt`, `Dmar` and `Ivrs` tests of
`tarwin-device` (27 passed), `PerformanceRequestTests` with its
benchmark (11 passed), `TraceRingTests` (7 passed). Not run: the two
probes, the end-to-end boots, and the tests of `tvmm`, `trfs`,
`tarwin-arch-aarch64` and the GPU guest. `decisions.md` has 1,979 distinct
identifiers: nine added, and one of the 1,971 of 7912 lost, AH-061,
which the change of 8015 dropped (section 38).

At 8240 the five changes that landed between 8117 and 8240 were taken
up (the other 118 are in other packages, and 8233 is this file's own).
Folded, because they wrote no entry here: 8156 (NET-065,
`MpMappingRing`) into section 21; 8166 (UP-048, a soft reboot that
fails in step 3 undoes the stop) into section 29, which answers open
question 33 as far as an implementation can; 8221 (IP-080, the
handles of a direct call in the receiving thread's message area) into
section 16. The entries their own changes wrote were found in place
and read against the sources: 8146 (BO-079, landing pads in
`tarboot`'s rv64 images) in section 6, 8201 (TS-138, the SMP
scheduling probes run `TarwinSchedKernel`) in section 12; both stand.
Run here: `MpMappingRingTests` (11 passed), the `SoftReboot`,
`DeviceQuiesce`, `ProcessStop` and `HostedSoftReboot` suites of
`tarwin-update` (39 passed), `ServiceTransitTests` (3 passed),
`ServiceContextTests` with its benchmark (18 passed). Not run: the
QEMU probes (`SoftRebootProbe`, the three SMP scheduling probes,
`tarboot`'s boots), `check-kernel-profile.sh` and `check-embedded.sh`.
`decisions.md` has 1,985 distinct identifiers: six added, none of the
1,979 of 8116 lost; AH-061 is still missing (section 38).
Line numbers
are those of the sequence at which an entry was written. Method: every section of the specification
was read, then each clause was searched for, ignoring letter case, in the
sources (not the tests) of every package, and cross-checked against each package's own statement
of what it does not yet prove ([coverage](coverage.md),
[platform ledger](../kcore/PLATFORM.md), package READMEs). A clause recorded
as present was found by name or by its defining constant at the cited file; it
was not re-tested here. A clause recorded as a gap had no source match for the
terms listed in the entry.

## Editing this file

This file is longer than 2,000 lines. Change it
with a patch to the lines concerned, never by reading it whole and writing
it back: a write made from a partial or an older copy loses what others
landed. The push that landed as main sequence 2505 cut the file in the
middle of the Appendix A entry and removed the three sections after the
ledger; they were missing until 2524. The push that landed as 2520 put
older text back into sections 12 and 19 and removed three rows of
`decisions.md`. The push that landed as 2643 put the section 28.3 text
of before 2637 back, removing the OB-053 entry; it was restored at 2645. The push that landed as 2654 did the same to the
PN-039 entries of sections 28 and 30 (`tarwin-panic/record`), restored at
2679. The push that landed as 4449 cut the file at line 5,906, inside
the section 27 entry, removing 2,182 lines (sections 27 to 38 and the
three sections after the ledger); the change of 4478 restored them, and
its result was compared here with the file at 4448: it differs only by
the entries the changes of 4449 and 4451 wrote.
`decisions.md` is written the same way and loses rows the same way: the
push that landed as 5294 added DV-102 and DV-103 and removed PD-070 and
LD-135, and the push that landed as 5338 put PD-070 and LD-135 back and
removed DV-102 and DV-103, which main at 5363 does not have although
`TARWIN-CHANGES.md:296` and `tarwin-device/README.md:306` cite them
(`cairn cat tessera tessera-packages/tarwin/docs/decisions.md --at 5319`
has both rows). Every other identifier of the file's rows from 5259 to
5338 is still there (compared by script). The change of 6268 put
DV-102 and DV-103 back; both are rows of the file at 6370.
The push that landed as 7582 (FZ-027, request 8211 revision 2, landed
"merged", authored on 7533) removed the rows LT-034 and LT-035, which
the file had at 7581 and main at 7724 does not have, although
`libtessera/README.md`, `libtessera/Sources/LibTesseraNative/Performance.swift`
and `Probes.swift` cite them
(`cairn cat tessera tessera-packages/tarwin/docs/decisions.md --at 7581`
has both rows, between LT-033 and LT-036). Every other identifier of
7531 is a row at 7724 (compared by script).
At 6497 the audit's workspace held, as an unpushed difference, the
text of section 24.2 CPUs from before 6466: a sync had left the older
lines where another writer's request had replaced them. Before
writing, compare the workspace with main (`cairn diff`) and take
main's lines for anything this round did not write.
The file
ends with the line "End of the audit."; a copy that does not is cut.

## Status words

| Status | Meaning |
| --- | --- |
| Conformant | The section's suite (section 34.1) passes on aarch64, x64 and rv64. Section 1.4 rule 3 accepts nothing less as "implemented". **No section has this status.** |
| Mechanism | The section's rules exist as package code with host tests, but no linked kernel runs them on a target. |
| Partial | Some of the section's rules exist as package code; the listed rules do not. |
| Gap | No implementation of the section's rules was found. |
| Informative | The section states no implementable rule. |

## Overall

1. There is no signed Tarwin kernel that boots to user space. Since main
   sequence 2418 there is a linked one: `tessera/build/tarwin-kernel`
   (`build-kernel.sh`, decisions IM-011 to IM-015) compiles the kernel
   packages as Embedded Swift with `-no-allocations`, links one image per
   architecture and boots it under QEMU to its "established" stage: running
   at the drawn virtual base on its own tables, direct map mapped, transition
   window dropped, trap vectors installed. Its README states what is not
   composed: `TarwinDevice` and `TarwinNet` do not compile in the kernel
   profile and are left out of a partial image; after the established stage
   the boot processor idles, with no scheduler, allocator, secondary
   processor or `tessera.init`; any exception halts (until 2983; since then a kernel fault
   after the memory stage panics, section 30); x64 reaches the stage
   only on a processor its speculation admission accepts. The image is
   unsigned and is staged by `tarwin-image-stage`, not booted through
   `tarboot` (on aarch64 the end-to-end harness also signs it under a
   disposable identity and has `tarboot` enter it, by the raw payload
   and since 3100 by the UEFI application under an enforcing Secure
   Boot, to the same `memory` stage: section 6, the entry of 3525).
   [coverage.md](coverage.md) still says "Release: blocked".
   The image build was rerun here for aarch64 with
   `TARWIN_KERNEL_PARTIAL=1` (`build-kernel.sh aarch64`, under `nice`; the
   workspace was synced from 2459 to 2483 while the 44 modules compiled, so
   the sources are of those sequences, the failing modules of 2483). 41
   modules compile in the kernel profile and link into an image;
   `TarwinDevice` is among them (DV-091), so the README's statement about
   it is out of date. Three are excluded: `TarwinNet` (allocating types in
   41 of its files; NET-036 at 2482 is the first tranche of its
   conversion), and `TarwinHV` with `TarwinHVCalls`, which the README does
   not list: `tarwin-hv/Sources/TarwinHV/X64ApicBus.swift:52` and `:136`
   index Swift arrays ("cannot use allocating type
   `_ContiguousArrayStorage<X64LocalApicRegisters>` in -no-allocations
   mode"), and `TarwinHVCalls` then finds no module `TarwinHV`. **Gap
   (§7.5, §23):** without `TARWIN_KERNEL_PARTIAL=1` the aarch64 kernel
   build fails, and a linked kernel has no hypervisor and no network
   stack. The x64 image was rebuilt the same way at 2501
   (`TARWIN_KERNEL_PARTIAL=1 build-kernel.sh x64`): the same three modules
   fail and are excluded, `TarwinHV` on the same two lines and `TarwinNet`
   with allocation errors in 39 of its 72 files (NET-036's second tranche
   landed at 2500). The x64 link holds 42,261 bytes of code and read-only
   data from 41 modules, because `--gc-sections` keeps only what the
   bootstrap reaches: the size itself shows that almost nothing of the
   subsystem packages is called from the image (item 3). rv64 was not
   rebuilt here.
   The aarch64 image was rebuilt and booted again in round 10
   (`TARWIN_KERNEL_PARTIAL=1 sh build-kernel.sh aarch64`, then
   `boot-check.sh aarch64` under QEMU 10.1; the workspace went from 2557 to
   2563 while the 44 modules compiled). The link now carries the
   landing-pad proof of 2550 (§13.14) and passes it; the image has 24
   relative relocations and reaches "established" with no exception. The
   same three modules are excluded: `TarwinNet` (allocating types still in
   three files the compiler names: `ApplicationPolicy.swift:66`,
   `DatagramEgress.swift:44`, `LegacyArrayForms.swift:333`), `TarwinHV` on
   the same two lines of `X64ApicBus.swift`, and `TarwinHVCalls` after it.
   `TarwinProbe` compiles and links, so the README's list
   (`tessera/build/tarwin-kernel/README.md:55`, "`TarwinHV`, `TarwinProbe`
   and `TarwinNet` do not compile") is out of date for it. The README's
   other statement stands: x64 supervisor shadow stacks are not activated
   (`:62`).
   rv64 was rebuilt and booted the same way for the first time here (the
   workspace at 2573 to 2583): the same three modules are excluded on the
   same lines, the image has 24 relative relocations, passes the
   landing-pad proof and reaches "established" with no exception. That
   boot has no SBI firmware: `boot-check.sh:51` starts QEMU with
   `-bios none`, and the machine-mode prologue `tarwin-image-stage
   --machine-entry` writes (`:50`) sets `menvcfg` and enters the kernel.
   So the rv64 image has run only where the harness turned its landing
   pads on (open question 12), never behind the SBI 2.0 firmware §5.1
   requires.
   Since 2604 (IM-017 to IM-019) the bootstrap has a fifth stage,
   "memory", after "established": the TBIB memory map is validated and
   carved into the page allocator, `tarwin-mm`'s region record is given
   the drawn ranges, and the boot processor moves to a thread stack, an
   exception stack and a control block placed in the randomized
   kernel-stacks and per-CPU ranges
   (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:107`,
   `:308`; `Bootstrap.swift:246` to `:275`). The boot processor then
   idles (`Bootstrap.swift:275`): no kernel heap, scheduler, secondary
   processor or `tessera.init`, and the structures are sized for one
   processor (`MemoryStage.swift:45`). The aarch64 image was rebuilt at
   2604 (`TARWIN_KERNEL_PARTIAL=1 sh build-kernel.sh aarch64`, 44
   modules, the same three excluded on the same lines as before):
   - **Gap (§8.3, `TARWIN-K0002`): the build fails.** The link succeeds
     and the stack-depth step then stops with "`TARWIN-K0002`:
     `KernelAddressLayout.insertNode` calls itself without an
     `activations` bound". The function is the recursive tree insertion
     of `tarwin-mm/Sources/TarwinMM/KernelAddressSpace.swift:133`, which
     the memory stage made reachable from the image; the change of 2604
     did not touch `stack-depth-aarch64.annotations`, and the source is
     the same at 2620. §8.1 rule 5: "Recursion is allowed only where a
     static bound on depth is stated and checked by the stack analysis".
     So `build-kernel.sh aarch64` writes no image at
     2604 to 2620, and the README's "All three architectures build"
     does not hold for aarch64 as the script stands; the 2,960-byte
     depth figure of §8 is of the image before this stage. x64 and rv64
     are not stack-checked (§8), which is why they build.
   - **Closed at 2746 (MM-198), rebuilt in round 17.** `tarwin-mm` no
     longer recurses: `insertNode` walks an explicit `TreePath`
     (`tarwin-mm/Sources/TarwinMM/KernelAddressSpace.swift:133`). Rebuilt
     with `TARWIN_KERNEL_PARTIAL=1 sh build-kernel.sh aarch64` (45
     modules; the workspace went from 2750 to 2781 while they compiled,
     `TarwinMM` at 2750): the stack-depth step passes, "stack depth 3248
     of 32768 bytes, deepest from tarwin_aarch64_thread_entry; 289
     functions, 349 call edges", and the script writes the image itself
     (132,176 file bytes, 25 relative relocations). `boot-check.sh
     aarch64` on that image under QEMU 10.1 reports stage word `…0004`,
     the memory stage, exceptions 0. `TarwinHV` and `TarwinHVCalls` now
     compile in the kernel profile; one module is still excluded:
     **Gap (§8.1 rule 2):** `TarwinNet` fails the no-allocation compile
     (916 diagnostics; the first three the compiler names are
     `tarwin-net/Sources/TarwinNet/ApplicationPolicy.swift:66`,
     `DatagramEgress.swift:44`, `LegacyArrayForms.swift:333`), so
     `build-kernel.sh aarch64` without `TARWIN_KERNEL_PARTIAL` still
     exits 1, and the image that passes is one without the network
     stack. The two sub-items around this one describe 2604 to 2745.
   - The image itself runs. Converted by hand from the linked ELF with
     the step the script would have run next (`tarwin-image-link …
     --landing-pads required`: 25 relative relocations, landing-pad
     proof passed), `boot-check.sh aarch64` under QEMU 10.1 reports the
     stage word `…0004`, the memory stage, with no exception. Under
     QEMU 6.2 the same image stays at the physical stage with no
     exception: that `max` processor lacks a mandatory feature and the
     kernel refuses it (§5.1), as intended.
   - `tarboot/soc/qemu/tarwin.sh`, the W0 path through `tarboot`, still
     passes only on `stage 3` (`tarwin.sh:43`); 2604 did not change it,
     and a kernel that reaches the memory stage publishes 4, which the
     script reports as "did not reach the established stage". Read, not
     rerun: the script signs its boot set with ML-DSA-65 through
     OpenSSL, and this machine's OpenSSL 3.0.2 has no such algorithm.
     See §36.2. (Changed at 5447: the script passes at stage 3 or later
     and was run on aarch64 to stage 5; see the §6 entry.)
   Since 5274 (IM-026 to IM-032, read at 5284) the bootstrap has a
   sixth stage, "scheduled" (stage word 5), after "memory": the boot
   processor gets its clock from the machine's counter, its local timer
   (through the GICv3 the device tree names on aarch64, the x2APIC
   TSC-deadline timer on x64, the Sstc comparator on rv64) and the
   single-processor run queue; the thread that ran the earlier stages
   becomes the idle thread and the bootstrap continues on a kernel
   thread the queue chose, which then sleeps
   (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:246`,
   `:290`). A variant build shows timer preemption between two threads
   that never yield (stage word 6). So "no scheduler" above is no
   longer true of the linked kernel; "no kernel heap, secondary
   processor or `tessera.init`" still is, the README lists them
   (`tessera/build/tarwin-kernel/README.md:92`), and `TarwinNet` is
   still the module a full build fails on (`:90`). Sections 6, 8, 12,
   17 and 18 have the details. The README claims the stage for aarch64
   and rv64 under QEMU 10.1 and says x64 stays at the virtual stage on
   QEMU's own processors. **Not confirmed here:** the aarch64 build was
   started at 5284 (`TARWIN_KERNEL_PARTIAL=1 sh build-kernel.sh
   aarch64`, under `nice`); the machine's shared compiler queue let
   only its first five modules compile before the round ended, so no
   image was linked or booted.
   **New at 6700:** `TarwinHV` has left the kernel profile again.
   `tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift:26` and `:50`
   (HV-030, the change of 6466) build option sets from array literals,
   which `-O -no-allocations` refuses; the conformance guest's build
   shows it and compiles the module over its heap instead. A full
   build of the kernel image therefore fails on `TarwinHV` as well as
   on `TarwinNet`, and the README's "`TarwinNet` is the one left"
   (`tessera/build/tarwin-kernel/README.md:90`) is out of date.
   Section 8 has the entry.
2. So no section is implemented in the sense of section 1.4 rule 3, and no
   milestone exit of section 36.2 has been met, including W0.
3. The largest gaps by subject, each detailed below: every subsystem after
   the bootstrap is uncomposed (sections 4, 10 to 22 run as packages, probes
   and the conformance guest, not from the kernel image); the context,
   unsafe and stack-depth checks of section 8 are not run on the linked image
   or on most packages; kernel hook sites for probes and trace events
   (sections 27, 28.2); the update, soft-reboot, panic, watchdog and recovery
   packages (sections 29, 30) have no platform implementation behind their
   protocols; NUMA (section 32); no suite on a reference device and no gate measured
   against Linux (section 34).

4. Read at 2449: the linked kernel's module list
   (`tessera/build/tarwin-kernel/build-kernel.sh:69`) has no `TarwinPanic`,
   `TarwinUpdate`, `TarwinObserve`, `TarwinObserveSites`, `TarwinPowerCalls`,
   `TarwinProbeEntries`, `TarwinFirmware`, `TRFSBlock` or `TRFSCpuAes`. So
   the image holds no code for sections 29 and 30, for the observation
   points of sections 27.3 and 28.2, for the power calls, for firmware
   enumeration (section 19.1) or for a TRFS volume on a block device
   (section 20.3), whatever its bootstrap would call.
   At 2983 `TarwinPanic` and `TarwinPanicEntry` joined the list
   (section 30); the others were still absent at 3028.
5. Read at 2449: most platform and call-context boundaries of the kernel
   packages have nothing behind them in a kernel. Of 179 public protocols
   declared in kernel package sources, 36 have a conformer in a kernel or
   package source, 20 only in on-target evidence (the conformance guest, a
   QEMU probe or the W1 bootstrap), 22 only in the hosted kernel, and 101
   only in host tests and tools or nowhere. The table is under
   [Boundary protocols](#boundary-protocols-and-what-conforms-to-them).

## Ledger

### §1 Status, scope and rules for implementers — Partial

- §1.4 rule 2 (Swift only, Embedded Swift, strict concurrency): the kernel
  packages are Swift; the freestanding gate is
  `conformance/check-embedded.sh`. Gap: `Tarboot` and `TarwinNet` fail the
  no-allocation embedded gate; `TarwinDevice` (DV-091), `TRFS` and
  `TRFSBlock` pass it. `tarwin-device/Sources/TarwinFirmware` (AML and
  device-tree interpretation, DV-092) allocates and is outside the gate.
- §1.4 rule 3 ("A section is implemented when its conformance tests (section
  34) pass on aarch64, x64 and rv64"): not met by any section.
- §1.4 rule 1 (choices recorded in Appendix B format): met,
  [decisions.md](decisions.md). Qualified at 3717: 176 decisions are
  recorded only in package files and four identifiers are used twice
  (section 38).
- §1.4 rule 2, in the linked image: `tessera/build/tarwin-kernel/build-kernel.sh`
  compiles every listed module with `-enable-experimental-feature Embedded
  -no-allocations` and fails on `TarwinNet` unless
  `TARWIN_KERNEL_PARTIAL=1` (its README, "What is not composed yet").
- Packages not named in §36.1's table: see §36.
- Re-read at 2583, with the rules numbered as the section numbers them
  (the three entries above carried the wrong rule numbers until then).
  **Gap §1.4 rule 2** ("Assembly appears only in architecture-specific
  entry, exception and context-switch code, isolated in the `tarwin-arch-*`
  packages. No other language is used"): a search of `tarwin/` for
  assembly and C sources outside the `tarwin-arch-*` packages and outside
  tests finds four places. The linked image assembles only
  `tarwin-arch-*/Sources/*Asm/Entry.S` (`build-kernel.sh:189`), so none of
  the four is in it today.
  - `trfs/Sources/TRFSAesAsm/{Aarch64,Rv64,X64}.S` (ST-051): the AES
    instructions of §20.3. It is not entry, exception or context-switch
    code and not in a `tarwin-arch-*` package.
  - `tarwin-update/trampoline/{aarch64,rv64,x64}.S` (UP-021): the
    soft-reboot trampoline of §29.3 step 3. It is entry code, outside the
    `tarwin-arch-*` packages.
  - `tarboot/soc/aarch64/Entry.S`, `tarboot/soc/qemu/kernel/Entry.S` and
    `early.S`, `tarboot/uefi/aarch64/Entry.S`: Tarboot's own entry code.
    §5 specifies Tarboot in this document, and §36.1 gives it a package
    of its own, so the rule's "isolated in the `tarwin-arch-*` packages"
    cannot hold for it as written (open question 13).
  - `tarwin-task/Sources/CTarwinTaskGate/Policy.c` and `Entry.S`: C over
    Mach and pthread interfaces, a target of the hosted task gate only
    (`tarwin-task/Package.swift:22`). It is not kernel code, but it is
    another language in a kernel package.

### §2 Terminology — Informative

Re-read at 2462 against the sections each term points to (the handle
value of §9.3 rule 1 is 8 + 36 + 20 = 64 bits; the ring of Appendix A.4;
the probe of §27.1; the boot-critical drivers of §4.2). No term
disagrees with its section.

### §3 Goals, non-goals and related work — Informative

The goals are measured by section 34.2; see §34. §3.2 re-read at 2462:
a search of the kernel packages' sources for a module loader finds none,
and hook points are registered once at start
(`tarwin-probe/Sources/TarwinProbe/HookPoint.swift:239`); the only
system-call table is LibTessera's (`tarwin-syscall`, see §10).

### §4 Architecture — Mechanism

- §4.2 (what is in the kernel): each listed subsystem has a package.
- §4.3 rule 2 (authority as handles to resources): the ten resource kinds are
  in `tarwin-object/Sources/TarwinObject/Resource.swift:4`.
- Composition: `tessera/build/tarwin-kernel` links the kernel packages into
  one image per architecture and runs the bootstrap only (see Overall 1).
- Gap: after the bootstrap only the page allocator is started (since
  2604, §14), so the kernel of §4.1 does not yet schedule, serve a heap
  allocation or serve a system call; the user-space
  services of §4.1 (`tessera.init`, Launcher, Namespace, Presence, the compile
  service) do not exist as Tarwin processes.
- §4.2 ("Every device driver" in user space): fifteen driver packages under
  `drivers/` (NVMe, UFS, USB host and storage, virtio, input, RTC, platform,
  the paravirtual and Adreno GPUs, and the hosted Mac drivers of
  TarwinHosted.md). They depend on the wire and DeviceKit modules
  (`TarwinDeviceKit`, `TarwinIPC`, `TarwinBlockWire`, `TarwinNetWire`).
  **Gap** (verified at 2604; "to verify" until then):
  `drivers/adreno-gpu/Sources/AdrenoGPU/{Discovery,Platform,Provider}.swift`
  import the kernel module `TarwinDevice` itself
  (`drivers/adreno-gpu/Package.swift:10`) and take the kernel registry's
  `HardwareDevice` record as their input (`Discovery.swift:17`, `:71`). A
  driver is a user-space process (§4.2) that reaches its device "through
  handles" (§4.3 rule 1); it cannot link a kernel module or be passed a
  kernel record. The driver's README says no platform profile admits a
  device yet, so the code does not run on hardware; the interface it is
  written against is the wrong side of the boundary. The other fifteen
  driver packages' sources do not import it (the virtio package's
  `BlockQTest` tool does, as a host test harness).
- Re-read at 2557, the boot-critical drivers of §4.2 one by one. Present
  as sources: GICv3 with ITS
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/GICv3.swift`,
  `GICv3ITS.swift`) and GICv4 (`tarwin-hv/Sources/TarwinHV/GICv4.swift`);
  x2APIC and IOAPIC
  (`tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift`); AIA
  (`tarwin-arch-rv64/Sources/TarwinArchRv64/AIA.swift`); SMMUv3, AMD-Vi and
  the RISC-V IOMMU (`tarwin-device/Sources/TarwinDevice/Smmuv3.swift`,
  `AmdVi.swift`, `RiscvIommu.swift`) and VT-d
  (`tarwin-arch-x64/Sources/TarwinArchX64/VtdTables.swift`); the TPM's TIS
  interface (`tarwin-boot/Sources/TarwinBoot/TPMFIFO.swift:17`); a watchdog
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/GenericWatchdog.swift`);
  the device tree (`tarwin-boot/Sources/TarwinBoot/DeviceTree.swift`).
  `drivers/` holds sixteen packages at 2557.
- **Gap, §4.2 ("the TPM 2.0 interfaces (CRB, TIS, firmware TPMs)"):** TIS
  only. No source of `tarwin-boot`, `tarboot`, `tarwin-security` or
  `tarwin-device` implements the command-response-buffer interface, which
  is the one x64 firmware TPMs present, nor a firmware TPM reached through
  a secure-world call. `TPMFIFO` runs over `TPMFIFORegisters`
  (`TPMFIFO.swift:5`); it is used by `tarboot`'s SoC entry
  (`tarboot/soc/aarch64/Main.swift`), a driver test tool and tests.
- **Gap, §4.2 ("the SoC secure element's mailbox"):** the code that needs
  a secure element states it as a protocol or an opaque reference
  (`tarwin-panic/Sources/TarwinPanic/Recovery.swift:47`,
  `tarwin-security/Sources/TarwinSecurity/VolumeKeys.swift:155`); there is
  no mailbox driver behind either.
- **Gap, §4.2 ("UEFI runtime services"):** no kernel package calls a
  runtime service (variables, time, reset, capsule); the UEFI code is
  `tarboot`'s use of boot services before the handoff.

- Re-read at 5495, clause by clause (last at 2557).
  - §4.1 and the left column of §4.2, row by row. Each kernel subsystem
    is a package under `tessera-packages/tarwin/`: objects, handles and
    rights `tarwin-object`, IPC `tarwin-ipc`, the system-call layer
    `tarwin-syscall`; scheduler `tarwin-sched`, virtual memory with
    the pagers, the compressor (`tarwin-mm/Sources/TarwinMM/Compressed.swift`,
    `CompressedSegment.swift`) and the kernel allocator `tarwin-mm`,
    time `tarwin-time`; image loader `tarwin-loader`, code signing and
    entitlement checks `tarwin-security`; TRFS `trfs`, the block layer
    `tarwin-block`; the network stack and packet filtering `tarwin-net`
    (`Sources/TarwinNet/PacketFilter.swift`); device access
    `tarwin-device`; GPU memory objects and fences `tarwin-gpu`; the
    hypervisor `tarwin-hv`; probes `tarwin-probe`, tracing
    `tarwin-trace`, power and thermal `tarwin-power`. The module list
    the kernel image is built from
    (`tessera/build/tarwin-kernel/build-kernel.sh:140` to `:150`)
    names `TarwinDevice` and not `TarwinDeviceKit`, so the manager's
    side of DeviceKit is not linked into the kernel, as the right
    column requires.
  - **The gap bullet above ("after the bootstrap only the page
    allocator is started") is superseded.** By its README
    (`tessera/build/tarwin-kernel/README.md:58` to `:67`) the linked
    kernel reaches a scheduler stage on aarch64 and rv64: the boot
    processor's clock, local timer and a run queue, with the bootstrap
    continuing on a kernel thread. **Gap that stands (§4.1):** the
    same README (`:92` to `:95`) says the kernel heap, secondary
    processors and the launch of `tessera.init` are not wired and the
    run queue is the single-processor bootstrap queue, and `TarwinNet`
    is still left out of a full build (`:88` to `:91`). So of the
    kernel box of §4.1 a linked kernel runs the page allocator, one
    processor's scheduling and time; no system call is served, and no
    user-space box of the diagram runs on it. (Read from the README;
    the image was not rebuilt in this round.)
  - §4.2, right column, "Every device driver: storage controllers,
    network interfaces, GPUs, NPUs, display, audio, input, USB, Wi-Fi,
    Bluetooth, cellular, sensors, cameras". `drivers/` holds 26
    packages at 5495: storage `nvme`, `ufs`, `usb-storage`, `virtio`;
    network `usb-net`, `virtio`; GPUs `tvgpu`, `adreno-gpu`,
    `metal-gpu`; input `input`, `ps2`, `i2c-hid`, `mac-hid`; USB
    `usb`; sensors `hid-sensors`; and the platform ones (`platform`,
    `gpio`, `pinctrl`, `i2c-designware`, `scmi`, `rtc`, `acpi-ec`,
    `acpi-power`, `acpi-thermal`). Display and audio exist only as the
    hosted Mac drivers (`mac-display`, `mac-audio`) and the
    paravirtual GPU's scanout. **Gap:** no driver source names Wi-Fi,
    cellular, a camera or an NPU, and Bluetooth is named only by
    `drivers/input` (searched, ignoring letter case, in the sources of
    `drivers/`, tests excluded). The rule §4.2 states is where such
    code lives, and no kernel package holds any of it, so nothing is
    on the wrong side; the classes are simply unwritten.
  - §4.2 ("Every device driver" in user space) and §4.3 rule 1 ("A
    driver can only reach the device it was given, through handles"),
    the imports of every driver source read again. The gap recorded
    above for `drivers/adreno-gpu` stands unchanged
    (`Sources/AdrenoGPU/Discovery.swift`, `Platform.swift` and
    `Provider.swift` import `TarwinDevice`). Three hosted drivers also
    import kernel modules: `drivers/metal-gpu`
    (`Sources/HostedMetalGPU/Resources.swift:4` to `:6`: `TarwinGPU`,
    `TarwinObject`, `TarwinSyscall`), `drivers/mac-display`
    (`Sources/MacDisplayDemo/Demo.swift`: `TarwinGPU`) and
    `drivers/mac-power` (`Sources/MacPowerDriver/Driver.swift:3`:
    `TarwinPower`, whose `PowerPageWriter` it uses to write the power
    page itself). They are macOS processes of the hosted kernel
    (TarwinHosted.md), where kernel and driver are both host code, so
    this is recorded as a boundary to watch and not as a gap of §4.2:
    a driver of a target kernel written the same way would link
    kernel code. The other driver packages' sources import the wire
    and DeviceKit modules only (`TarwinDeviceKit`, `TarwinIPC`,
    `TarwinBlockWire`, `TarwinNetWire`); `drivers/virtio`'s
    `Tools/BlockQTest` imports kernel modules as a host test harness,
    as before.
  - §4.2, right column, "DNS resolution, TLS, QUIC, VPN protocols,
    Wi-Fi management": no source of `tarwin-net` names DNS, TLS or
    QUIC (searched as words), so the kernel's stack stops where the
    table says. "DeviceKit's manager (matching, power policy,
    restart)": `tarwin-device/Sources/TarwinDeviceKit` (not in the
    kernel's module list, see above). "The compile service and its
    JIT and finalizer", "System services": no package under
    `tessera-packages/tarwin/` is one of them as a Tarwin process;
    the top-level `init`, `presence` and `devicekitd` packages are the
    current system's (`package.kira`) and were not read here.
  - §4.2, the boot-critical row, the three gaps of 2557 searched for
    again. **All three stand.** "CRB ... firmware TPMs": no source
    under `tessera-packages/tarwin/` names CRB or a command-response
    buffer, and none reaches a firmware TPM by a secure-world call;
    the transports are `TPMFIFO` and, since 5338, the hosted window
    (§5). "The SoC secure element's mailbox": the secure element is
    still a protocol or an opaque reference where it is needed
    (`tarwin-panic/Sources/TarwinPanic/Recovery.swift:47`,
    `tarwin-panic/recovery/Sources/TarwinPanicRecovery/Erase.swift:8`,
    `tarwin-security/Sources/TarwinSecurity/VolumeKeys.swift:155`),
    with no mailbox driver behind any of them. "UEFI runtime
    services": the only sources that read the runtime-services table
    are `tarboot`'s (`tarboot/Sources/Tarboot/FirmwareExit.swift:195`,
    `FirmwareSecurity.swift`, `uefi/Support.swift`), before the
    handoff; no kernel package reads the UEFI system table address
    the boot information block carries (Appendix A.1, offset 48) to
    call one. The watchdog is no longer aarch64's alone:
    `tarwin-panic/Sources/TarwinPanic/ChipsetWatchdog.swift`,
    `GenericWatchdog.swift` and `SoCWatchdog.swift`. "Early console
    (UART or firmware framebuffer, debug images only)": the
    framebuffer console refuses anything but a debug image
    (`tarwin-boot/Sources/TarwinBoot/DebugConsole.swift:32`,
    `guard debugImage`); its one caller is the stage-0 kernel
    (`tessera/build/tarwin-stage0/Kernel/Entry.swift:70`), not the
    linked kernel.
  - §4.3 rule 2 ("receive it as handles to privileged resources ...
    never by identity"): the kernel packages' sources were searched
    for a decision taken on a service's name (a comparison with
    `tessera.init` or another `tessera.` name, an `isLauncher` or
    `isInit` test). The only matches are `tarboot`'s and the W0
    verifier's lookup of boot-set members by path
    (`tarboot/Sources/Tarboot/BootSetInventory.swift:165`, `:264`;
    `tarwin-loader/w0/Sources/TarwinW0Verify/Stage1.swift:109`),
    which choose what is loaded and grant nothing. No authority by
    identity was found.
  - §4.3 rule 3 states no rule of its own beyond sections 6.4 and
    25.6; see those entries.
  - Status stays Mechanism.

- Folded at 7347 (AH-059, the change of 7341; read, tests not run),
  §4.2's firmware interfaces and §5.2 ("the UEFI system table (through
  which the kernel reaches the runtime services)").
  - The hosted machine has a model of the firmware's side:
    `HostedRuntimeServices`
    (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/RuntimeServices.swift:329`),
    installed with `installRuntimeServices` (`:985`) and reached
    through `HostedRuntimeServicesAccess` (`:1008`): variables
    (`getVariable` `:1054`, `nextVariable` `:1065`, `setVariable`
    `:1075`, `queryVariableInfo` `:1088`), time and wake-up time
    (`:1098` to `:1154`), the virtual address map (`:1189`, `:1195`),
    `resetSystem` (`:1212`) and capsules (`:1224`, `:1240`). A platform
    reset reaches it from `Reset.swift:169`.
    `RuntimeServicesTests.swift` has 16 tests.
  - AH-059 records that authenticated variables are checked with
    HMAC-SHA256 under an enrolled key in place of PKCS#7 signatures;
    that is a property of the model, not of a kernel.
  - **Gaps that stand.** This is the firmware the tests of a caller
    would run against, and there is no caller: no source outside
    `tarwin-arch-hosted` names `HostedRuntimeServices` or
    `installRuntimeServices`. Status stays Mechanism.

### §5 Hardware requirements — Partial

- Feature discovery exists per architecture (`tarwin-arch-aarch64`,
  `tarwin-arch-x64`, `tarwin-arch-rv64`: PAuth, BTI, MTE, GCS, CET, LA57,
  Sv48, Zicfiss and others appear in source).
- §5.1 ("A system whose CPUs do not all meet the mandatory column is not
  supported"), read at 2449: each architecture has a processor-set type
  that accumulates every CPU's decoded features and answers `supportsTarwin`
  only when all of them meet the mandatory column, and counts an optional
  feature as present only when every CPU has it: `ArmProcessorSetFeatures`
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ProcessorFeatures.swift`),
  `X64ProcessorSetFeatures`
  (`tarwin-arch-x64/Sources/TarwinArchX64/ProcessorFeatures.swift:254`,
  VMX or SVM closure included) and `RvProcessorSetFeatures`
  (`tarwin-arch-rv64/Sources/TarwinArchRv64/ProcessorFeatures.swift:304`,
  the RVA23S64 closure). The loader has a baseline feature set
  (`tarwin-loader/Sources/TarwinLoader/BaselineFeatureSet.swift`).
  The linked aarch64 kernel reads it (AA-054): `processorFeatures()` in
  `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift`
  returns nil for a processor that does not meet the column, and the
  physical stage halts before translation is on.
  **Gap:** no other kernel source outside tests reads `supportsTarwin` of
  any of the three, so the linked x64 and rv64 kernels do not refuse a
  machine on it; the linked x64 kernel applies its speculation admission
  only (Overall 1). The aarch64 composition starts one processor, so the
  set it checks has one member.
- Re-read clause by clause at 2604. This entry said until then that
  `tarboot` does not refuse a machine and left three §5.2 rows "to
  verify"; both were wrong for aarch64. `tarboot` has its own admission,
  apart from the kernel's `supportsTarwin`, and both aarch64 payloads run
  it before anything is loaded:
  - §5.1, every CPU from its own registers:
    `admitAArch64ProcessorEvidence`
    (`tarboot/Sources/Tarboot/AArch64ProcessorAdmission.swift:36`) decodes
    the `aarch64.base` fields, EL2 with VHE, PAN2, the 16 KiB granule, the
    GICv3 system-register interface and the timer frequency; the UEFI
    payload admits the boot CPU and probes each other CPU of the firmware
    inventory (`tarboot/uefi/aarch64/Main.swift:218`, `:225`), the SoC
    payload does the same (`tarboot/soc/aarch64/Main.swift:245`), and
    `addProcessor` (`tarboot/Sources/Tarboot/Platform.swift:91`) refuses
    the machine on the first CPU that misses the column and intersects the
    optional features ("features count as present only if every core has
    them"). PSCI 1.1: `validTarwinPSCIVersion`
    (`tarwin-boot/Sources/TarwinBoot/PSCIProcessorState.swift:13`) inside
    `admitAArch64SecondaryCPUHold`. A refusal prints `TARWIN-B0004` with
    the reason (`uefi/aarch64/Main.swift:128`).
  - §5.2, every row: `admitsPlatform` (`Platform.swift:52`) refuses
    without verified boot, an IOMMU covering every DMA-capable device, a
    protected root with a monotonic counter and sealed storage, or an
    entropy source (`:53`); below UEFI 2.9 or ACPI 6.4 on UEFI systems
    (`:59`) and below device tree 0.4 otherwise (`:65`); below 8 GiB on a
    phone or tablet and 16 GiB elsewhere, or 256 GB of storage (`:69`);
    below NVMe 1.4 or UFS 4.0 (`:74`, `:76`). `admitTarwinPlatform`
    (`:129`) returns the token boot preparation requires. The UEFI payload
    observes each fact (`uefi/aarch64/Main.swift:188` to `:198`; IOMMU
    coverage from DMAR, IVRS or IORT,
    `tarboot/Sources/Tarboot/FirmwareTables.swift:263`, BO-056).
  - §5.1 rv64: the raw payload admits every hart through
    `admitRV64ProcessorEvidence` (`tarboot/soc/rv64/Main.swift`,
    `admitMachineProcessors`), on evidence read from the hart's device
    tree node (`tarwin-boot/Sources/TarwinBoot/RV64TreeEvidence.swift`),
    SBI and the hart's own `vlenb` (BO-068). Run on QEMU 10.1 `virt`,
    where the harness names `ss1p13` for the harts.
    The rv64 application (`tarboot/uefi/rv64`, BO-071) admits every hart
    through the same function on evidence from the hart's RHCT entry
    (`tarwin-boot/Sources/TarwinBoot/RV64TableEvidence.swift`,
    `firmwareRV64ProcessorEvidence` in
    `tarboot/Sources/Tarboot/FirmwareTables.swift`); on QEMU 10.1 under
    EDK II `tarboot/tests/RV64TransferProbe` shows every hart's evidence
    and the shortfall "a hart is below RVA23S64". IOMMU coverage on rv64
    is read from RIMT (`rimtCoversAllDevices`,
    `tarboot/Sources/Tarboot/FirmwareIOMMU.swift`, BO-071).
  - §5.1 x64: the x64 application (`tarboot/uefi/x64`, BO-069) admits
    every processor through `admitX64ProcessorEvidence`
    (`tarboot/uefi/x64/Machine.swift`, `surveyProcessors`), on CPUID and
    VMX capability words each processor reads itself; firmware's
    multiprocessor services run the read on the application processors
    (`tarboot/Sources/Tarboot/FirmwareProcessorService.swift`). Run on
    QEMU `q35` under EDK II with Secure Boot enforcing: the application
    refuses the machine with TARWIN-B0004, "a CPU lacks CET shadow
    stacks". Gap: no emulated x64 CPU meets the column, so an admitted
    x64 machine has not been observed; SVM machines are decoded
    (`X64ProcessorAdmission.swift`) but the read of AVIC evidence has
    never run on AMD hardware.
  - §5.1 rv64 ("AIA (Ssaia, IMSIC, APLIC)"), BO-072: tarboot's rv64
    admission takes, beside the `Ssaia` bit, each hart's interrupt
    evidence from the platform description
    (`tarwin-boot/Sources/TarwinBoot/RV64InterruptEvidence.swift`: a
    supervisor-level IMSIC interrupt file for the hart and an APLIC that
    delivers to that IMSIC by message; from the device tree on the raw
    payload, `tarboot/soc/rv64/Main.swift`, from the MADT in the
    application, `tarboot/uefi/rv64/Machine.swift`), and
    `admitRV64ProcessorEvidence`
    (`tarboot/Sources/Tarboot/RV64ProcessorAdmission.swift`) refuses a
    hart without all three. Tests `RV64InterruptEvidenceTests`,
    `rv64BootAdmissionNeedsTheInterruptFileAndTheWiredDomainBesideSsaia`.
    **Gap:** the kernel side is unchanged (`RvProcessorSetFeatures` takes
    the extension bit only).
  - **Gap, §5.2 SoC path:** on the SoC payload the IOMMU, verified-boot
    and storage rows are what the boot chain declares in the device tree
    (`tarwin,iommu-covers-all`, `tarwin,verified-boot`,
    `tarwin,boot-storage`,
    `tarboot/Sources/Tarboot/SoCChainEvidence.swift:48`), not what
    `tarboot` observes, and the root of trust is a TPM 2.0 only
    (`soc/aarch64/Main.swift:225`, "no TPM 2.0 root of trust"): "a SoC
    secure element implementing DICE" is not accepted as one there,
    although `tarwin-boot/Sources/TarwinBoot/Dice.swift` exists.
- §5.2 ("A device not behind an IOMMU is never given to a driver"), read
  at 2604: a registry record's IOMMU group is optional
  (`tarwin-device/Sources/TarwinDevice/HardwareRegistry.swift:59`), and
  `assign` returns no lease for a node without one (`:603`). **Gap:**
  `TARWIN-D0001`, the diagnostic §35 gives this case, is never
  constructed (`DeviceDiagnosticCode.deviceWithoutIommuCoverage`,
  `DriverRestart.swift:45`, has no user outside the trace catalogue; see
  §35).
- **Gap, §5.3 ("Tarwin exposes the hardware facts that policy reads
  (`System.info`)"), read at 2604:** the call provider exists
  (`tarwin-syscall/providers/Sources/TarwinKernelCalls/SystemInfoCalls.swift`)
  and ends at `SystemInfoContext.copyInfo`, whose only conformers are in
  tests and LibTessera's target probe. No kernel source fills the six
  topics from the admitted hardware, so nothing exposes the facts.
- Gap: no run on a reference device (§5.2, §5.3).
- Folded at 4111 (AH-045, the change of 3886; read, tests not run),
  §5.2 on the hosted machine: every `HostedResetDomain` owns a TPM 2.0
  behind the FIFO register window
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/RootOfTrust.swift`,
  `Digest.swift`; `Tests/TarwinArchHostedMachineTests/RootOfTrustTests.swift`).
  It is a device of the hosted machine model for code that drives a
  TPM; `HostedTPM` has no user outside its package, so no boot path
  measures into it and it is not evidence for a root of trust on a
  target. The gaps above stand.
- Folded at 4254 (AH-046, the change of 4236; read, tests not run),
  §5.2 ("sealed storage") on the hosted machine: the same TPM now runs
  HMAC, policy and trial sessions and the policy commands, so an NV
  index whose read needs a policy over the PCRs releases its contents
  only to a session whose digest matches (`RootOfTrust.swift`, three
  session slots; `RootOfTrustTests.swift`, with a parity scenario
  against `swtpm`). `HostedTPM` is still constructed only by
  `HostedResetDomain` (`Reset.swift:55`) and driven only by its tests:
  nothing seals a key of section 32 into it, and the gaps above stand.
- Folded at 4581 (AH-048, the change of 4542; read, tests not run):
  the hosted machine has a 16550A serial port
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SerialPort.swift:55`,
  `HostedSerialPort`), eight byte-wide registers mapped as device
  memory, with FIFOs, the divisor latch, loopback, overrun and its
  interrupt line; `Tests/TarwinArchHostedMachineTests/SerialPortTests.swift`
  (ten tests) and a benchmark (`Benchmarks.swift:911`). It is a device
  model for the code that will drive the early console (§4.2, §6.6)
  and the debugger's serial line (§28.5): no source outside the
  package constructs a `HostedSerialPort`, and no kernel package has a
  16550A driver for it to run. The gaps above stand.

- Re-read clause by clause at 5363 (last at 2604). What the entries
  above say of the mandatory column and of §5.2 was found again, with
  these changes and additions:
  - Moved, not changed: the SoC payloads' platform admission is now
    shared (`tarboot/soc/Boot.swift`), and the root-of-trust refusal
    is at `:209` ("no TPM 2.0 root of trust"), followed by "the
    platform does not meet section 5.2" (`:225`). No DICE secure
    element is accepted there; the gap stands.
  - §5.1, kernel side: unchanged. `supportsTarwin` of a processor set
    is read by one source outside the architecture packages and tests,
    `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:65`.
    The linked x64 and rv64 kernels still refuse no machine on it.
  - **§5.1, the column "Used when present", read feature by feature
    for the first time.** A feature is "used" when a source other than
    the decoder acts on it; none of what follows runs in a linked
    kernel except where section 8's entry says so.
    - aarch64. Used by architecture code: MTE2 and MTE3
      (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/MemoryTagging.swift`),
      GCS (`KernelThreadStack.swift`, `ExceptionStack.swift`), EPAN
      (`ControlFlowIntegrity.swift:106`), LPA2 at both stages
      (`StageOne.swift`, `tarwin-hv/Sources/TarwinHV/ArmStageTwo.swift`),
      SVE2 and SME2 (`ScalableVectorState.swift`,
      `LazyVectorControl.swift`). FPAC is decoded and required by the
      security enforcement set when present
      (`tarwin-security/Sources/TarwinSecurity/SecurityEnforcement.swift:124`).
      GICv4.1 is decoded (`ProcessorFeatures.swift:120`) and the ITS
      source states that the physical-MSI path does not use the vPE
      commands (`GICv3ITS.swift:31`); the only other source that
      names it is the hosted machine's direct-injection
      model of it (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/DirectInjection.swift:4`).
      **Gap:** FEAT_NV2 and FEAT_RME are decoded
      (`ProcessorFeatures.swift:131`, `:132`) and no other source
      names them: there is no nested virtualization on aarch64 and no
      Arm CCA realm support.
    - x64. Used: LA57 (`CPUStart.swift`, `InitialState.swift`), PKS
      (`SupervisorProtectionKeys.swift`), AVX-512 with AVX10 on the
      same state image (`EagerAVX512State.swift:37`), AMX through XFD
      (`LazyAMXState.swift`). **Gaps:** FRED, TDX and SEV-SNP are named
      by no source of `tarwin/` or of the linked kernel (searched for
      the words, ignoring case, outside tests). LASS is a bit of the
      hardening feature set and makes enhanced user-access separation
      required when set
      (`tarwin-security/Sources/TarwinSecurity/Hardening.swift:50`,
      `SecurityEnforcement.swift:132`), but `tarwin-arch-x64` neither
      decodes it nor sets the control bit, so nothing sets that bit of
      the set from a processor. APX is a loader target name only
      (`tarwin-loader/Sources/TarwinLoader/TargetClosure.swift:62`):
      no source decodes it from CPUID or saves the extended general
      registers.
      `X64OptionalProcessorFeatures` has three members (LA57, PKS,
      IBPB; `ProcessorFeatures.swift:11` to `:13`).
    - rv64. Used: Sv57 (`AddressSpaceID.swift`, `InitialState.swift`).
      **Gap:** Smmtt is decoded (`ProcessorFeatures.swift:235`) and
      used by nothing; "confidential-computing extensions" and "later
      profile extensions" have no source.
  - §5.1 ("except where section 12.8 allows otherwise"): section 12.8
    is load balancing and allows nothing about features; the rule
    meant is §12.6 rule 3 ("On systems whose cores differ in optional
    features, processes whose images use a feature present on only
    some cores are confined to those cores"). Corrected in the
    specification (see Corrections). The implementation side is where
    section 12's entry leaves it: the processor sets intersect the
    optional features (`commonOptionalFeatures`), and the per-CPU
    eligibility of §12.6 is the scheduler's `cpuEligible`
    (`tarwin-sched/Sources/TarwinSched/Placement.swift:35`).
  - §5.2 ("A device not behind an IOMMU is never given to a driver"):
    found again (`HardwareDevice.group` is optional,
    `tarwin-device/Sources/TarwinDevice/HardwareRegistry.swift:59`;
    `assign` returns nil without one, `:603`). `TARWIN-D0001` is still
    constructed by no source: `deviceWithoutIommuCoverage` has a
    catalogue row and an observe site
    (`tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift:39`)
    and nothing raises it.
  - §5.3 (`System.info`): the gap above is narrowed. The hosted kernel
    conforms to `SystemInfoContext`
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/DiagnosticsIntegration.swift:43`)
    and fills the six topics with what the host knows; by its own
    comment, device certification, attestation and the OS version are
    reported as zero. **Gap that stands:** no conformer in the linked
    kernel, and none that reads the hardware `tarboot` or the processor
    set admitted, so the facts a tier policy would read (CPU features,
    memory, storage) reach `System.info` on no target.
  - Status stays Partial.
- Folded at 5363 (AH-051, the change of 5338; read, tests not run),
  §5.2 root of trust on the hosted machine: `HostedTPMWindow`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/RootOfTrustWindow.swift:15`)
  is the hosted TPM's register window in the six member shapes of
  `tarwin-boot`'s `TPMFIFORegisters`, over the chip's bus or over a
  device mapping, so that `TPMFIFO`, the transport `tarboot` and the
  stage-0 kernel run on hardware, can run on the hosted chip. The
  package does not import `tarwin-boot`; its test declares the shape
  and runs a transport over it
  (`Tests/TarwinArchHostedMachineTests/RootOfTrustTests.swift:175`,
  `:629`). **Gap that stands:** no source outside the package and its
  tests names `HostedTPMWindow`, so the extension AH-051 describes
  ("an empty extension in a higher package") has not been written and
  no boot path measures into the hosted TPM.

- Folded at 5495 (AH-052, the change of 5432; read, tests not run),
  §5.2 row "Random" ("A hardware entropy source (FEAT_RNG, RDSEED,
  Zkr, the TPM, or a SoC TRNG)") on the hosted machine:
  `hardwareRandomSeedWord(into:)`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/HardwareEntropy.swift:77`)
  is one attempt at the CPU's entropy instruction, which stores a word
  or fails and leaves it; `installEntropySource` (`:46`) gives the
  machine a conditioner that can run dry (`entropyUnderflowCount`,
  `:118`) or no instruction, and `failEntropySource` (`:66`) removes
  it for good. Four tests
  (`Tests/TarwinArchHostedMachineTests/HardwareEntropyTests.swift`).
  **Gap (§5.2, "Random"), found while reading it:** the instruction
  has a port on each ISA, `armHardwareRandomWord` and
  `armHardwareRandomReseededWord`
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:242`,
  `:253`), `x64HardwareRandomSeedWord` and `x64HardwareRandomWord`
  (`tarwin-arch-x64/Sources/TarwinArchX64/ArchitecturalPrimitives.swift:90`,
  `:104`) and `rv64HardwareEntropySample`
  (`tarwin-arch-rv64/Sources/TarwinArchRv64/HardwareEntropy.swift:39`),
  and none of the five, nor the hosted one, is called by any source
  of `tessera-packages/tarwin` or `tessera/build` outside its own
  package's tests. AH-052 says retry and fallback are left "to the
  composition"; no composition draws from the instruction, so a
  kernel's only entropy is the 64-byte seed of the boot information
  block (Appendix A.1, offset 96), and the admission of §5.2's row
  (`admitsPlatform`, above) is the one place the source is asked for.

- Folded at 7724 (AH-060, the change of 7551; `FirmwareACPITests`
  run here, 11 passed), §5.2 Tables ("ACPI 6.4 or later on UEFI
  systems; device tree (specification 0.4 or later) otherwise"):
  `HostedMachine.acpiTables(_:at:configurationSpaces:)`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareACPI.swift:265`)
  writes the machine `firmwareTree` writes as ACPI tables: XSDT, a
  hardware-reduced FADT, MADT, GTDT, PPTT, SPCR for a 16550 or PL011
  console, MCFG, and a DSDT with one processor device per CPU carrying
  `_LPI` and one device per board device.
  - The tests read the tables back with a reader of their own
    (`ReadACPI`,
    `Tests/TarwinArchHostedMachineTests/FirmwareACPITests.swift`),
    written from ACPI 6.4 and independent of the writer. That shows
    the bytes are well formed; it is not a kernel reading them.
  - **Standing:** `acpiTables` has no caller outside its tests. No
    kernel package that reads ACPI (`tarboot`, `tarwin-boot`,
    `TarwinPowerACPI`) is run on these tables, and no hosted conformance run boots from
    them, so this closes nothing of the section's gaps. AH-060 states
    that operating points and thermal zones are not written.

- Folded at 7912 (AH-061, the change of 7856; read, tests run), §5.2
  ("a SoC secure element implementing DICE, with monotonic counters
  and sealed storage"), §4.2 ("the SoC secure element's mailbox"),
  §6.4 rule 1 (DICE) and §6.5 rule 3 (the monotonic counter "held in
  the TPM's NV storage or the secure element"). The hosted machine
  can now have the part: `HostedSecureElement`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SecureElement.swift:127`),
  installed by `HostedResetDomain.installSecureElement` (`:613`) and
  reached through `HostedSecureElementMailbox` (`:636`).
  - It keeps the compound device identifier inside the part and
    derives the next one from a measurement, closes derivation for
    the boot, keeps a public measurement chain, attests it to a nonce
    under a key the manufacturer can derive, keeps 64-bit counters
    that only go up, and seals bytes in a slot to one or two chains.
    Commands take time on the machine's counter; a reset before a
    command's time has passed means it never happened. Counters and
    slots outlive every machine of the domain; a soft reboot restarts
    nothing.
  - Run here: `SecureElementTests` (15 passed). Its benchmark is
    `testSecureElementCommandsDoNotGrowWithWhatThePartHolds`
    (`Tests/TarwinArchHostedMachineTests/Benchmarks.swift:1936`).
  - Not in the specification, chosen by AH-061 and recorded here: the
    mailbox's registers and commands, symmetric attestation with no
    certificate chain, and sealing to two chains. The specification
    names the part and none of its interface; no contradiction was
    found. `tarwin-security`'s `DiceAttestation.swift` builds a
    certificate chain, which this part does not produce: the two are
    different readings of "attestation" on a DICE platform and
    nothing joins them yet.
  - **Standing:** the only code that speaks to the mailbox is the
    test's own `SecureElementKernel`
    (`Tests/TarwinArchHostedMachineTests/SecureElementTests.swift:9`).
    No kernel package has a mailbox driver, so the §4.2 gap above
    ("there is no mailbox driver behind either") stands, and
    `tarboot`'s SoC entry still accepts a TPM 2.0 only
    (`tarboot/soc/Boot.swift:198`, "no TPM 2.0 root of trust"). What
    changed is that a part a hosted kernel would speak to now exists.
    It changes no status.

### §6 Boot — Partial

- §6.2: UEFI path `tarboot/Sources/Tarboot/UEFIKernelBoot.swift`; SoC path
  `tarboot/Sources/Tarboot/SoCKernelBootPreparation.swift`. The raw aarch64
  payload for SoC chains is `tarboot/soc` (`aarch64/Main.swift`, built by
  `soc/build.sh`; decisions BO-051 to BO-055). On QEMU `virt` at EL2 with
  swtpm (`soc/qemu/run.sh`) it admits the platform and both CPUs, selects the
  slot from the TPM, verifies the hybrid boot-set signature against the
  enrolled root and prints TARWIN-B0001 for a tampered set. `soc/qemu/boot.sh`
  packs a complete section 6.3 set (`tarboot-set`, decision BO-061), each
  image linked by `tarwin-image-link` and signed (`tarwin-image-sign`), and
  boots it: the payload admits the early images, measures, places and
  relocates the kernel and transfers under section 6.6 to a test kernel
  (`soc/qemu/kernel`) that checks EL2, MMU off, masked interrupts, the block
  through `readHandoff`, its physical and relocated virtual base and the
  held CPU, twice at different placements. The early images in that set are
  stand-ins and the kernel is the test kernel, not Tarwin. The PE32+
  application for aarch64 is `tarboot/uefi`
  (`aarch64/Main.swift`, built by `uefi/build.sh`; decisions BO-057, BO-058).
  Under EDK II on QEMU `virt` at EL2 with Secure Boot enforcing and swtpm
  (`uefi/qemu/run.sh`) firmware loads it only when signed, it reads the
  section 5.2 facts (Secure Boot, UEFI and ACPI versions, IORT coverage, TPM
  NV state, NVMe Identify of the boot disk) and admits both CPUs through
  PSCI. Started directly it refuses the machine with TARWIN-B0004, because
  the EDK II builds available here report UEFI 2.70 and ACPI 6.3.
  `uefi/qemu/boot.sh` (decision BO-066) starts it behind a QEMU-only platform
  stand-in that reports UEFI 2.10 and ACPI 6.5, on a machine whose IORT sends
  every requester ID through the SMMUv3: the unchanged application then
  selects slot A from the TPM, verifies and measures a complete signed set
  read from the EFI system partition, exits boot services, leaves firmware's
  translation and transfers under section 6.6 to the test kernel, which
  passes the same checks as on the raw payload, twice at different
  placements. `uefi/qemu/slots.sh` runs section 6.5 on the same path
  (decision BO-067): tries and fallback to the other slot across the cold
  restarts tarboot asks firmware for, a confirmed boot raising the TPM
  counter, a set below the counter refused, recovery from the recovery
  volume by fallback and by request, and tarboot handing back to firmware
  when nothing is bootable. Not run on that path: the composed Tarwin
  kernel, and firmware that meets section 5.2 by itself.
  The rv64 raw payload (`tarboot/soc/rv64`, BO-068) passes `boot.sh` and
  `slots.sh` of `tarboot/soc/qemu` with `TARBOOT_ARCH=rv64` on QEMU 10.1
  `virt` after OpenSBI; the composed Tarwin kernel has not been booted
  through it.
  The x64 application (`tarboot/uefi/x64`, BO-069) builds with
  `uefi/build.sh x64` and starts under EDK II on QEMU `q35` with Secure
  Boot enforcing (`uefi/qemu/run.sh`, `TARBOOT_ARCH=x64`), where it stops
  at the section 5.1 refusal. Its section 6.6 half (processors reset by
  INIT, tarboot's four-level identity map entered from four-level and
  from five-level paging, kernel entry with `rdi` = block) is run by
  `tarboot/tests/X64TransferProbe/run.sh` with 3 and 4 processors, and
  checked against QEMU's own register view. Not run: a signed boot set
  through the x64 application to a kernel, which needs a CPU QEMU does
  not emulate.
  The rv64 application (`tarboot/uefi/rv64`, BO-071) builds with
  `uefi/build.sh rv64` and starts under EDK II on QEMU 10.1 `virt`
  (`uefi/qemu/run.sh`, `TARBOOT_ARCH=rv64`), where it stops at the first
  section 5.2 refusal: that firmware has no Secure Boot and no TPM driver.
  Its section 5.1 and 6.6 half (every hart's evidence from MADT, RHCT, SBI
  and the hart's own `vlenb`; ExitBootServices; `satp` = 0; the other harts
  stopped per SBI HSM; kernel entry in HS-mode with `a0` = hart, `a1` =
  block) is run by `tarboot/tests/RV64TransferProbe/run.sh` with 4 harts.
  Not run: a signed boot set through the rv64 application to a kernel,
  which needs RISC-V UEFI firmware with Secure Boot and a TPM, and a CPU
  model at RVA23S64.
  UFS boot storage on UEFI (BO-073): when the image did not come from an
  NVMe namespace, `firmwareBootStorage`
  (`tarboot/Sources/Tarboot/FirmwareStorage.swift`) asks the UFS host
  controller on the image's device path (EFI_UFS_DEVICE_CONFIG_PROTOCOL)
  for the Device descriptor's version and the Geometry descriptor's raw
  capacity; tests `ufsVersionComesFromTheDeviceDescriptor`,
  `aUFSDescriptorOfAnotherKindOrCutShortIsNotRead`,
  `ufsCapacityIsTheWholeDeviceInHalfKilobyteUnits`,
  `onlyAnOrdinaryUFSLogicalUnitNodeNamesAUnit`,
  `ufsStorageMeetsTheHardwareRowOnlyFromVersionFourAndFullSize` (host).
  Gap: the firmware calls of that path have not run: neither EDK II
  build QEMU ships binds QEMU's `ufs` device, and there is no reference
  device.
- §6.3: configuration parser `tarboot/Sources/Tarboot/BootConfiguration.swift`;
  member inventory (`tessera.init`, `devicekit.manager`, system image root
  hash) `tarboot/Sources/Tarboot/BootSetInventory.swift:165`.
- §6.4: PCR 8 and 9 `tarboot/Sources/Tarboot/ProtectedBootAdmission.swift:112`;
  PCR 10 `tarwin-boot/Sources/TarwinBoot/ProcessMeasurement.swift:34`; PCR 11
  and 12 indices `tarwin-boot/Sources/TarwinBoot/RootMeasurement.swift:4`;
  DICE `tarwin-boot/Sources/TarwinBoot/Dice.swift:25`. On a machine, the
  boot-test kernel both QEMU boot runs enter (`tarboot/soc/qemu/kernel/Main.swift`)
  checks with `eventLogRecordsBootSet`
  (`tarwin-boot/Sources/TarwinBoot/FirmwarePCRReplay.swift`) that the event
  log it was handed records the SHA-256 of the boot set in memory on PCR 8
  and the configuration on PCR 9, each once (decision BO-074); host test
  `aLogRecordsTheBootSetOnlyWithItsDigestOnceAndInOrder`.
  The same kernel then reads PCR 8 and PCR 9 from the TPM and requires
  what the log replays to from the reset value (`registersHoldTheLog`,
  `replayMeasuredPCR`, `matchesFirmwarePCRs`; decision BO-075), finding the
  TPM in the device tree or, under UEFI, in the DSDT. Run at 5447 on QEMU
  10.1 against swtpm: raw payload aarch64 and rv64 (`soc/qemu/boot.sh`) and
  the UEFI application on aarch64 (`uefi/qemu/boot.sh`) print
  "ok   the TPM's PCR 8 and PCR 9 hold what the event log replays to".
  Not run: the UEFI application on x64 and rv64.
- §6.5: tries and success flag `tarwin-boot/Sources/TarwinBoot/Slots.swift:4`,
  `BootSuccess.swift:16`; rollback counters
  `tarboot/Sources/Tarboot/SoCKernelBootPreparation.swift:77`; a refused set
  is charged to its slot and the machine restarts into the next selection
  (`chargeRefusedBootSet`, `tarwin-boot/Sources/TarwinBoot/ProtectedSlotSelection.swift`,
  decision BO-062). `tarboot/soc/qemu/slots.sh` runs fallback from a set
  with an invalid signature (B0001, B0003), refusal below the counter
  (B0002), the counter rising after a confirmed boot, and recovery selection
  on QEMU aarch64 with a recovery-slot copy of the test set. §6.5
  rule 4 ("A recovery boot set lives in its own partition, signed with the
  same chain, and can reinstall both slots"; also §30.3): the
  reinstallation is `reinstallSlot`
  (`tarwin-update/Sources/TarwinUpdate/RecoveryReinstall.swift:54`, UP-032,
  landed at 2641): it runs only when the boot information block's slot is
  recovery, takes the slot out of the boot order, formats its volume,
  writes the train's whole system image and boot set and arms the slot
  with three tries (`tests/TarwinUpdateTests/RecoveryReinstallTests.swift`,
  host). Gap: no recovery boot set is built, no image contains a program
  that calls `reinstallSlot`, and no release tool publishes the whole
  image and the per-slot manifests it reads.
- §6.2 rule 3, read at 2453: recovery by key combination, failed-boot
  counter or request `tarboot/Sources/Tarboot/FirmwareInput.swift` and
  `UEFIKernelBoot.swift:291` (Ctrl-R, `isTarbootRecoveryKey`,
  `FirmwareInput.swift:15`); on a SoC chain the chain's
  `tarwin,recovery-key` declaration (`SoCChainEvidence.swift`,
  `tarboot/soc/Boot.swift`, BO-078; `soc/qemu/slots.sh` "recovery key
  held"); leaving boot services
  `tarboot/Sources/Tarboot/FirmwareExit.swift`. No shell exists in
  `tarboot`.
- §6.6: entropy fields `tarwin-boot/Sources/TarwinBoot/BootInfo.swift:16`.
- §6.7: PSCI `tarwin-arch-aarch64/Sources/TarwinArchAarch64/PSCIStart.swift:24`;
  x64 start-up `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:82` and
  the ACPI multiprocessor wakeup mailbox
  `tarwin-arch-x64/Sources/TarwinArchX64/CPUStart.swift:42`; rv64
  `tarwin-arch-rv64/Sources/TarwinArchRv64/SecondaryStart.swift:2`.
- Evidence on a target: one fixed, single-CPU Arm debug run entered the
  kernel at EL2 and extended PCR 10 (coverage.md). No signed `tessera.init`
  start on any architecture.
- Re-read clause by clause at 2645. What stands beside the entries above:
  - §6.1 ("boot-critical drivers, memory, scheduler", "starts the early
    processes from the boot set", "mounts the system image (TRFS) through
    the boot-device driver", "init starts the system services"): the
    linked kernel does none of the four (Overall 1); the chain ends at the
    kernel's established stage.
  - §6.2 rule 1 ("built for each architecture as a PE32+ UEFI application
    and as a raw payload for SoC boot chains"): `tarboot/uefi` holds
    `aarch64` and `x64` (BO-069), `tarboot/soc` holds `aarch64` and
    `rv64` (BO-068); `tarboot/uefi/rv64` is the rv64 application
    (BO-071), a PE32+ image whose header is written by hand because no
    toolchain emits PE32+ for RISC-V. Gap: the composed x64 and rv64
    kernels are entered through `tarwin-image-stage`, not through
    `tarboot`.
  - §6.3, members: `tessera.init`, `devicekit.manager`, `LibTessera`,
    `system.trfs.root`, the drivers in load order and up to sixteen
    members under `dtoverlays/` are authenticated by
    `tarboot/Sources/Tarboot/BootSetInventory.swift:166`, `:281`. "The
    device-tree overlays for the platform, if any": the raw payload
    copies the chain's tree into its arena (`tarboot/soc/Boot.swift:258`)
    and merges every overlay in member order before any image byte is
    written (`tarboot/Sources/Tarboot/SoCKernelBootPreparation.swift:297`,
    engine `tarwin-boot/Sources/TarwinBoot/DeviceTreeOverlay.swift`,
    decision BO-070); an overlay that does not apply refuses the boot
    set (`:380`). Evidence: `DeviceTreeOverlayTests`,
    `soCKernelBootHandsOverTheTreeWithTheBootSetOverlaysMerged`, and the
    QEMU test kernel requiring the overlay's node
    (`tarboot/soc/qemu/kernel/Main.swift`). Gap: under UEFI the platform
    description is ACPI, a firmware-published device tree is passed
    through unchanged and overlays are authenticated and measured but
    not applied (BO-070).
  - §6.3 slot rule: `tarboot/Sources/Tarboot/BootConfiguration.swift:57`,
    `:59` (`slotMismatch`), charged to the slot by `chargeRefusedBootSet`
    at `UEFIKernelBoot.swift:310`, `:390` and `soc/aarch64/Main.swift:131`.
  - §6.4 rule 1, DICE: `deriveDiceCompoundID` is called by
    `tarboot/Sources/Tarboot/ProtectedBootAdmission.swift:223`.
  - §6.4 rule 2 ("The kernel extends PCR 10 with each early process's
    image hash before running it"): the one caller of `measureEarlyProcess`
    outside tests is `tessera/build/tarwin/Sources/TarwinW1Bootstrap/InitMeasurement.swift:37`
    (`measureAuthorizedQEMUInit`, the W1 bootstrap, `tessera.init` only);
    the linked kernel of `tessera/build/tarwin-kernel` measures no process
    and starts none. ("and PCR 11 with the system image snapshot's root
    hash before mounting it"): `measureSystemSnapshotRoot` is called only
    by `tarwin-update/Sources/TarwinUpdate/Measurement.swift:46`
    (`measureSystemRoot`, the measure step of a live activation's mount);
    no boot path mounts a system image, so none measures one.
  - §6.4 rule 3: `measureSoftRebootBootSet` behind
    `tarwin-update/Sources/TarwinUpdate/Measurement.swift:58`
    (`extendPCR12`); see §29.
  - §6.5 rule 2 ("`tessera.init` sets the success flag once the system
    services are up"): `confirmRuntimeBootSuccess`
    (`tarwin-boot/Sources/TarwinBoot/BootSuccess.swift:16`) has no caller
    outside tests: no system call or kernel composition reaches it, and
    there is no `tessera.init`. On QEMU the confirmation in
    `tarboot/soc/qemu/slots.sh` is the test's own.
  - §6.5 rule 3: the floor is read and raised by
    `tarboot/Sources/Tarboot/FirmwareCounter.swift:26`, `:39` and
    `ProtectedBootAdmission.swift:279` (`advanceConfirmedBootFloor`).
  - §6.6, the block's contents: every field the paragraph lists is in
    `BootInfo` (`tarwin-boot/Sources/TarwinBoot/BootInfo.swift:4`: map,
    `rsdp` or `deviceTree`, `uefiTable`, framebuffer with its geometry,
    `bootSet` and size, eight entropy words, the event log, `slot`,
    `security`, `kernelVirtual` and `kernelPhysical`), with `options` and
    `panicRecord` beside them (Appendix A.1). The entry states are checked
    by `AArch64EntryState.swift`, `X64EntryState.swift` and
    `RV64EntryState.swift` of the same package.
  - §6.7 ("Each CPU enables its security features ... before it runs any
    other kernel code"): the secondary entries do so in assembly before
    their first call into Swift: aarch64 PAN, the PAC keys and the BTI and
    PAC enables of `SCTLR_EL2`
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:267`), x64
    the boot CPU's `CR4` and supervisor CET
    (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:317`, `:336`), rv64
    `senvcfg` and SUM (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:248`;
    the machine-mode half of Zicfilp and Zicfiss is open question 12's
    subject). Gap: the linked kernel starts no secondary CPU
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:201`:
    "This composition starts none"), so these paths run only in the
    architecture packages' own QEMU probes.
- Folded at 3525 (QE-008 to QE-011, the change of 3100; BO-069, the
  change of 3074, whose entries in sections 5 and 6 above were read
  against `tarboot/uefi/x64` and `tarboot/tests/X64TransferProbe` and
  stand as written; read, not run). §6.1 and §6.2 as one chain: the
  end-to-end harness has a configuration `secure-uefi`
  (`conformance/e2e/run.sh`, its README "What runs" item 7): an EDK II
  that enforces Secure Boot with a disposable identity enrolled as
  platform key, key exchange key and only signer starts tarboot's
  platform stand-in (BO-066), which reports the versions §5.2 asks for
  and has firmware verify and start the unmodified aarch64 application;
  tarboot admits the platform, selects the slot, loads, authenticates
  and measures a complete boot set whose kernel is the composed one,
  signed under a disposable identity
  (`assemble-kernel-boot-set.sh`), exits boot services and enters it.
  `boundaries.tsv:19` records `aarch64 secure-uefi kernel-bootstrap
  kernel-core chain-ends,kernel-composition-partial`: the kernel
  published its `memory` stage. This is the first recorded boot in
  which the linked kernel is entered by tarboot from a signed boot set
  on the UEFI path (the raw payload did so already, `:12`), and it
  supersedes Overall 1's "staged by `tarwin-image-stage`, not booted
  through `tarboot`" for aarch64. **Gaps that stand:**
  - The steps between admission and kernel entry are credited, not
    observed (QE-011): the application has no console after it exits
    boot services, so a stage word published after an admission line and
    no refusal stands for slot selection, load, authentication,
    measurement, placement and exit. The harness does not read the TPM's
    PCR 8 and 9 or the event log on this path.
  - What stands in: the firmware's reported UEFI and ACPI versions (the
    stand-in reports UEFI 2.10 and ACPI 6.5; the EDK II under it reports
    2.70 and 6.3, which the `stock` rows still refuse), the early
    members of the boot set (init, the DeviceKit manager, LibTessera and
    the NVMe driver are tarboot's stand-in image; the system image
    member is a hash), and the signing identities. The kernel starts no
    process, so the boot ends where the directly staged one does.
  - The harness has not followed tarboot to the other architectures:
    `boundaries.tsv:15` and `:20` record `x64 tarboot-uefi` and
    `x64 secure-uefi` as `no-kernel-entry-path`, and `:17` records
    `rv64 soc-chain` the same way, and its README says "tarboot has no
    x64 or rv64 image yet" and "rv64 has no payload"
    (`run.sh:466`: "tarboot has neither a raw payload nor a UEFI
    application for rv64"). The rv64 raw payload exists
    (`tarboot/soc/rv64`, BO-068, section 5 above) and since 3074 the
    x64 application (`tarboot/uefi/x64`, BO-069). So those three rows describe the
    harness, not the tree; the x64 application would end at its §5.1
    refusal on any emulated processor (section 5 above), the rv64
    payload has a runner of its own (`tarboot/soc`, `boot.sh`) that the
    harness does not call.
- §6.6, §6.7 at 5274 (IM-026; read at 5284, nothing run). The composed
  kernel now publishes stage word 5 (`scheduled`,
  `tessera/build/tarwin-kernel/Sources/TarwinKernel/BootRecord.swift:43`)
  where it published 4, and 6 in the preemption variant. Two observers
  of that word on main were not changed with it:
  - **Gap (evidence):** the end-to-end harness decodes stages 1 to 4 and
    reads any other number as unknown
    (`conformance/e2e/Sources/BootChainEvidence/KernelStage.swift:29` to
    `:33`); an unknown stage ends the chain at `kernelEntry` with
    `kernelStageUnknown` (`:69`), below the `kernelBootstrap` it
    reported for stage 4. So a kernel built from main at 5274 or later
    and entered by `tarboot` through that harness is reported as having
    got less far than the kernel of 5273, although it got further. The
    aarch64 results recorded above for 3100 and 3525 ("to the same
    `memory` stage") describe kernels before 5274. Not run here.
  - `tarboot/soc/qemu/tarwin.sh` passed only on `stage 3` until 5447 and
    so failed on every kernel since 2604. It now passes at the established
    stage or a later one and follows `TARBOOT_ARCH`. Run at 5447 on QEMU
    10.1 with a composed aarch64 kernel linked from main that day: two
    boots through the raw payload, `stage 5` (`scheduled`) at two
    different virtual bases.
  - rv64, §5.1 "Zicfiss and Zicfilp in supervisor mode": until 6113
    `tarboot` admitted a hart on the two extensions alone, and the
    composed rv64 kernel entered through it took an illegal instruction on
    its first shadow-stack store under QEMU 10.1's OpenSBI (v1.5.1, no
    firmware-features extension), where nothing can switch supervisor
    shadow stacks on. Each hart is now admitted only when landing pads and
    shadow stacks are in force for supervisor mode or its SBI firmware
    will grant them (decision BO-076): `tarboot_supervisor_integrity`
    (`tarboot/soc/rv64/Integrity.S`) observes the hart and asks firmware,
    on the boot hart and on every other hart in its SBI HSM probe;
    `rv64SupervisorIntegrityEvidence` and `admitRV64ProcessorEvidence`
    (`tarboot/Sources/Tarboot/RV64ProcessorAdmission.swift`) reduce and
    judge it. Tests `supervisorIntegrityIsWhatTheHartEnforcesOrItsFirmwareWillGrant`,
    `supervisorIntegrityIsUnavailableWhereNothingCanSwitchItOn`,
    `rv64BootAdmissionNeedsBothIntegrityFeaturesInSupervisorMode`. Run on
    QEMU 10.1 `virt`, `-cpu max`: under OpenSBI 1.7 (`TARBOOT_SBI`)
    `soc/qemu/boot.sh` passes with two harts, `tests/RV64TransferProbe`
    reports both features grantable on each of four harts, and
    `soc/qemu/tarwin.sh` with a composed rv64 kernel linked from main on
    2026-12-03 reaches `stage 5` twice at different bases; under QEMU's
    own OpenSBI the probe reports both unavailable on every hart and
    `boot.sh` ends in TARWIN-B0004 ("firmware gives supervisor mode no
    landing pads or shadow stacks").
    The "in force" case: `tarboot`'s rv64 images carry landing pads
    (decision BO-079; `soc/build.sh`, `uefi/build.sh`, checked by
    `soc/rv64/landing-pads.sh`), and the kernel is entered through a
    register that is no link register, so an enforcing hart demands a
    landing pad of the kernel's first instruction. Run on QEMU 10.1
    `virt`, `-cpu max`, OpenSBI 1.7: `soc/qemu/boot.sh` boots a fourth
    time behind `soc/qemu/integrity-stage.S`, a chain stage that has
    firmware switch both features on for supervisor mode before it jumps
    to `tarboot`; the test kernel reaches `BOOT-TEST PASS` and reports
    both enforced as it was entered (its own probe takes the
    software-check exception a missed landing pad raises), and neither on
    the boots without the stage. With `TARBOOT_INTEGRITY=in-force`
    `soc/qemu/tarwin.sh` enters the composed rv64 kernel linked from main
    on 2026-12-03 the same way, and it reaches `stage 5` twice at
    different bases; `tests/RV64TransferProbe` passes built with landing
    pads.
    **Gap:** the UEFI application's refusal for this fact
    (`uefi/rv64/Machine.swift`, `hartShortfall`) is reached only through
    the transfer probe, since QEMU's EDK II is refused earlier, and no
    UEFI firmware here runs an application with landing pads enforced.
  - §6.7: no secondary processor is started
    (`kernelSecondaryBootstrap` halts, `ArchAarch64.swift:355`); the
    gap above stands.
- Re-read clause by clause, caller by caller, at 5516 (last re-read at
  2645). The rv64 kernel image was rebuilt from main at 5516 (result
  under §6.1 below; not booted: the machine's QEMU is 6.2 and
  `boot-check.sh` needs 10.1). Nothing else was run. What changed and
  what was not recorded before:
  - §6.1 ("boot-critical drivers, memory, scheduler"): the linked
    kernel has memory and, since 5274, the boot processor's scheduler
    (stage 5, `tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:293`).
    It still starts no boot-critical driver, no early process, mounts
    nothing and has no `tessera.init`: the last three lines of the
    chain are run by nothing.
  - §6.1, the composed image on rv64: `build-kernel.sh rv64` with
    `TARWIN_KERNEL_PARTIAL=1` compiles 45 of the 46 modules, links, and
    **passes the stack-depth check** ("stack depth 4080 of 24576 bytes,
    deepest from tarwin_rv64_kernel_entry; 309 functions, 656 call
    edges"); `stack-depth-rv64.annotations` has 39 lines where section
    34 counted 21 at 4943. So rows `:16` and `:17` of
    `conformance/e2e/boundaries.tsv` (`rv64 staged-kernel` and
    `rv64 soc-chain`, both `kernel-composition-unbuildable`) describe a
    tree before 5516 and have not been recorded again. `TarwinNet` is
    the one module left out: its kernel-profile compile reports 838
    errors, all of them allocating types under `-no-allocations`, and
    without `TARWIN_KERNEL_PARTIAL=1` the build stops there (§1.4
    rule 2, recorded in section 1). The x64 image was not rebuilt
    in this round (its build was started and stopped unfinished, the
    machine being shared); whether it passes its stack-depth check at
    5516 is not known here.
  - §6.1, the harness against the tree: `conformance/e2e/run.sh:483`
    still says "tarboot has a raw payload and no UEFI application for
    rv64" and records `rv64 tarboot-uefi` and `rv64 secure-uefi` as
    `no-kernel-entry-path` (`boundaries.tsv:18`, `:21`);
    `tarboot/uefi/rv64` has been that application since BO-071. The
    x64 rows `:15` and `:20`, which the entry of 3525 above quotes as
    `no-kernel-entry-path`, read `kernel-composition-unbuildable` since
    4862 (section 34).
  - §6.2 rule 2 and §6.5 rule 1, wording (TW-046, corrected here): the
    section used "boot configuration" for two objects, the signed
    member of the boot set (§6.3, measured into PCR 9 by §6.4 rule 1)
    and what the protected firmware variable holds (§6.5 rule 1), and
    §6.2 rule 2 had `tarboot` read "the boot configuration" before it
    selects the slot whose boot set holds one. The second object is now
    "the slot state". `tarboot` has always had two:
    `BootConfiguration` (`tarboot/Sources/Tarboot/BootConfiguration.swift:10`,
    BO-010) and `ProtectedSlotConfiguration` behind `ProtectedSlotStore`
    (`tarwin-boot/Sources/TarwinBoot/ProtectedSlotSelection.swift:37`,
    BO-012).
  - §6.2 rule 2, the order ("reads the slot state, selects a slot,
    loads ..., verifies ..., measures ..., applies kernel address
    randomization, exits boot services, and jumps"):
    `enterMeasuredKernelOnUEFI`
    (`tarboot/Sources/Tarboot/UEFIKernelBoot.swift:228`) runs them in
    that order: `selectProtectedBootSlot` (`:295`), the read of the
    pair (`:300`), `prepareMeasuredKernelBoot` (`:332`: authentication,
    then the configuration's slot and floor, then `measure`, then
    `reserveKernel` at a drawn position), `firmware.finish` (`:415`),
    `enterKernel` (`:446`). A set that is refused is not measured.
  - §6.2 rule 3 ("when a key combination, a failed-boot counter or a
    recovery request selects it"). UEFI: all three
    (`UEFIKernelBoot.swift:293`, Ctrl-R, BO-016; `chooseSlot`,
    `tarwin-boot/Sources/TarwinBoot/Slots.swift:23`, which returns
    recovery when neither slot has an attempt left; the request byte of
    the slot state, BO-036). The raw payload: counter and request
    the same way, and the key combination as the chain's
    `tarwin,recovery-key` declaration (BO-078, `SoCChainEvidence.swift`,
    `tarboot/soc/Boot.swift`), each exercised by `soc/qemu/slots.sh`.
    **Gap:** the payload reads no input itself, and no chain for a
    real device exists that reads its keys and makes the declaration;
    the QEMU harness makes it.
  - §6.3 ("kernel options allowed by the image's signature"; Appendix
    A.1 offset 200, "only options the boot set's signature allows").
    The parser takes the allowance as two arguments, a mask of options
    and a function from a flag's spelling to its bit
    (`parseBootConfiguration`, `BootConfiguration.swift:102`), and
    refuses a configuration that asks for anything outside them. The
    allowance is a function of the signer class the boot set's
    signature verified under (`bootFlagBit`, `allowedBootKernelOptions`,
    `tarboot/Sources/Tarboot/BootSecurityState.swift`, BO-077): the
    three UEFI applications and the raw payload pass it the class their
    `archiveSignature` just established. This train defines the flag
    `debug`, for the release key and the user-enrolled platform key,
    and no option bit, so the block's command options are zero and a
    configuration naming an option is refused (host tests
    `soCKernelBootRefusesFlagsAndOptionsTheSignatureDoesNotAllow`; on
    QEMU `soc/qemu/boot.sh` boots a `debug` set). The update service's
    authority still passes "no flags" (UP-029), so it refuses to
    install a debug set.
  - §6.3 ("canonical JSON"): closed, ordered and byte-exact (BO-010).
    The member also carries `securityVersion`, which is where §6.5
    rule 3's "each boot set carries a security version" is kept; §6.3's
    parenthesis lists slot, flags and kernel options and not it. Not a
    contradiction: the parenthesis is not said to be complete.
  - §6.5 rule 1 ("in a protected firmware variable (or the SoC's
    equivalent)"): on every path, UEFI included, the slot state is a
    16-byte TPM NV index (BO-012; `tarboot/Sources/Tarboot/FirmwareProtectedSlot.swift:4`
    under firmware, `0x01505401` over the TIS FIFO on a SoC chain,
    BO-054), not a UEFI variable. BO-012 reads the clause as naming no
    encoding. See open question 34.
  - §6.5 rule 2 ("`tarboot` decrements the counter before booting an
    unconfirmed slot ... A slot whose counter reaches zero is abandoned
    and the other slot is booted"): `chooseSlot` (`Slots.swift:23`)
    read case by case: an unconfirmed slot with tries left boots with
    one fewer, persisted before the boot (`selectProtectedBootSlot`
    writes and reads back); with none left the other slot is taken if
    it is confirmed or has tries; with neither, recovery; a stored
    count above 3 or an active slot above 1 selects recovery. A
    confirmed slot is never charged. `confirmRuntimeBootSuccess` still
    has no caller outside tests and the conformance guest
    (`conformance/guest/Sources/GuestCases/BootAndUpdate.swift:114`,
    which confirms over a store of its own).
  - §6.5 rule 4: the entry above ("no image contains a program that
    calls `reinstallSlot`") is superseded by section 30's:
    `TarwinPanicRecovery.reinstallSlot`
    (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/Slots.swift:157`)
    and `recoverSlots` (both slots, PN-050) call it under
    `RecoveryProgram` (PN-053). What stands is section 30's gap: no
    recovery boot set is built that runs that program.
  - §6.6, the paragraph on the block (corrected here to agree with
    Appendix A.1): it had "the UEFI runtime services table" where A.1
    offset 48 is the "UEFI system table physical address", listed three
    of the five security bits of offset 176, and did not name the
    physical base, the command options or the panic record of offsets
    192, 200 and 208. `tarboot` writes the system table's address
    (`UEFIKernelBoot.swift:274`).
  - §6.6, who writes the security state (A.1 offset 176; BO-077):
    - bit 0 (Secure Boot): the UEFI composition sets it after its
      firmware admission (`UEFIKernelBoot.swift`); the raw payload
      from the chain's declaration (`tarboot/soc/Boot.swift`).
    - bit 1 (debug image): the `debug` flag of the signed boot
      configuration (`bootInfoForMeasuredKernel`, `KernelPlacement.swift`).
    - bit 2 (developer mode): byte 11 of the protected slot object,
      read before selection on both paths (`UEFIKernelBoot.swift`,
      `soc/Boot.swift`), or on the raw payload the chain's declaration;
      measured into PCR 9 behind the boot configuration
      (`measureSoCBootSet`, `FirmwareBootServices.measureBootSet`).
      `setProtectedDeveloperMode` (`tarwin-boot`) is the write; **gap:**
      nothing in the running system calls it yet. The recovery
      program rebuilds an unreadable slot object with the mode off
      (`tarwin-panic/recovery`, `Slots.swift`).
    - bit 3 (standard installation): the boot set verified under the
      user-enrolled platform key (`bootIsStandardInstallation`).
    Host tests `soCKernelBootReportsDebugImageAndStandardInstallationFromWhatWasSigned`,
    `soCMeasurementInDeveloperModeExtendsPCR9OnceMore`,
    `developerModeIsStoredOnceAndSurvivesEveryBootTransition`; on QEMU
    `soc/qemu/boot.sh` boots a `debug` set on a chain in developer mode
    and the test kernel finds state 7 and the measurement;
    `uefi/qemu/boot.sh` sets the object's byte and requires state 5,
    the measurement, and the byte still set after the boot. **Gap:**
    the user-platform class (bit 3) is covered by host tests only; no
    QEMU run enrols a platform root.
    - bit 4 (soft reboot): `tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:171`.
    §25.5 rule 3 ("Developer mode and debug images are measured and
    appear in attestations") and §4.2 ("early console (UART or firmware
    framebuffer, debug images only)") depend on bits 1 and 2; the attestation statement takes them
    as arguments (section 25) that nothing fills from the block.
  - §6.6, who reads the block. The linked kernel reads the train, the
    eight entropy words, the two kernel bases, the memory map, the
    device tree and the boot set's extent
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:40`,
    `:50`, `:77`, `:107`; `DeviceMemory.swift:49`; `MemoryStage.swift:152`).
    **Gap:** it reads none of the RSDP, the UEFI system table, the
    framebuffer, the event log, the slot, the security state, the
    command options or the panic record address: nothing in it
    behaves differently in recovery, on a debug image, in developer
    mode or after a soft reboot, and the log it would extend (§6.4
    rule 2) is not opened.
  - §6.6 ("the framebuffer description (for the early console on debug
    images and the boot splash)"): `tarboot` fills the description
    from GOP (`UEFIKernelBoot.swift:276`) and the raw payload leaves it
    zero. **Gap:** no source of `tarwin/` or `tessera/build/` draws a
    boot splash (no match for "splash" outside this file), and the
    framebuffer console (`tarwin-boot/Sources/TarwinBoot/DebugConsole.swift:31`)
    is constructed only by `tessera/build/tarwin-stage0/Kernel/Entry.swift:71`,
    with `debugImage: true` written as a literal.
  - §6.6, entry state, aarch64 ("data and instruction caches clean to
    the point of coherency for the loaded images"): both aarch64
    loaders clean the loaded range by `dc cvac` and invalidate by
    `ic ivau` before the transfer (`tarboot/soc/aarch64/Entry.S:186`,
    `:195`; `tarboot/uefi/aarch64/Entry.S:139`, `:148`).
  - §6.7 ("PAN, BTI, PAC keys, CET, Zicfiss and Zicfilp, SMEP, SMAP,
    UMIP"), the boot processor: x64 sets SMEP, SMAP, UMIP and CET in
    `CR4` where CPUID enumerates each, and `IA32_S_CET`, before its
    first call (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:564`
    to `:618`); aarch64 sets PAN at `:135` and the keys and the
    `SCTLR_EL2` enables at `:232` to `:250` of its `Entry.S`. The gap
    of 2645 stands: no composition starts a secondary processor
    (`ArchAarch64.swift:351`; the x64 and rv64 compositions name no
    start call).

### §7 Images and the loader — Mechanism

- §7.1, read at 2456: the profile is checked when an image is inspected.
  Page size per machine `tarwin-loader/Sources/TarwinLoader/Image.swift:7`;
  a `PT_LOAD` that is misaligned, carries a flag other than R, W and X, or
  is both writable and executable is refused (`Image.swift:68`), as is one
  that shares a protection page with the segment before it (`LoadOrder`);
  `PT_DYNAMIC` and `PT_INTERP` are refused (`Image.swift:121`). The seven
  note types are captured once each, a repeat being an error
  (`ELF64.swift:13`); sections `ELFSections.swift`.
- §7.2 step 2: CPU features `TargetSupport.swift:114` (`TVISA-RT-0004`);
  `svec` mode `SVecAdmission.swift:18` (`TVISA-RT-0002`). Step 4: trap-site
  and unwind tables are validated by `ImageExceptionTables.swift:525`;
  registration with a process is `ImageLoadRegistration.swift`.
- §7.2 step 1: train, expiry and signature admission
  `tarwin-loader/Sources/TarwinLoader/TrainAdmission.swift:68`; revocation and
  the 182-day developer limit `RevocationAdmission.swift:35`.
- §7.2, §34.1 "Loader and code signing" on target:
  `tarwin-loader/tests/LoaderExecutionProbe/run.sh` links the freestanding
  loader and security modules into a bare-metal guest for each ISA and runs
  admission of a signed image, its refusals (altered content, altered
  signatures, unpinned root, expired, revoked, wrong train, wrong target),
  page-in verification with tampering after load, and both relocation kinds
  (on aarch64 through `pacia`). The image is the aarch64 interop fixture on
  every guest; the kernel paths that would call these entry points at
  process creation are not part of it.
- §7.2 step 3: RIDL link check `RIDLBinding.swift:123`; initializer order
  `ImageInitializers.swift:3`; sharing `ImageSharingCache.swift:9`.
- §7.3: dispatch selection and GPU entries
  `PlainImageBindingInstallation.swift:199`, `:330`; system-call range
  `SystemCallRange.swift`.
- §7.5, §7.6: placement in 2^18 slots `tarboot/Sources/Tarboot/Placement.swift`
  (`chooseKernelVirtualBase`), drawn from the kernel's own position set
  (`KernelPositions`, decision BO-064; agreement with `TarwinImage` is tested
  by `tarwin-image/tests/TarwinImageLinkTests/KernelPositionAgreementTests.swift`);
  relative relocations `tarboot/Sources/Tarboot/BootLoader/RelativeRelocations.swift:69`;
  independent region slides `tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1471`.
- §7.4: compile-service role and sealed Code objects
  `tarwin-security/Sources/TarwinSecurity/CompileService.swift`; page-in of
  sealed pages through the image BLAKE3 tree
  `tarwin-loader/Sources/TarwinLoader/SealedCodePaging.swift` (policy and
  object state, hosted tests; not yet called by the memory-object or process
  packages).
- Re-read at 2765. §7.1 rule 1 ("Type `ET_DYN`, little-endian, machine
  `EM_AARCH64`, `EM_X86_64` or `EM_RISCV`"): the header check is
  `tarwin-loader/Sources/TarwinLoader/Image.swift:32` (class 64-bit,
  little-endian, kind 3, the machine equal to the target loaded for).
  §7.3 ("The `.tirload` section holds, in order"): the directory reads the
  eight tables in the specification's order
  (`LoaderRecords.swift:8`, `:19`); a ninth, "Dispatch fields", follows
  the feature table only under version 2 of the section
  (`tarwin-loader/IMAGE-WIRE.md:77`), a table §7.3 does not list (it
  carries the field layout TVISA.md gives dispatch sets; recorded here,
  not a deviation of the eight).
  §7.2 ("The loader is part of the kernel. To load an image into a
  process, it"): since 2744 the place a kernel does so is one call,
  `ProcessLaunchMachine.prepareProcess`
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift:61`,
  called at `:187`). **Gap, unchanged in substance:** no source but the
  host test machine implements it; the linked kernel compiles
  `TarwinLoader` and uses it for its own placement only
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:74`,
  `ImageBoundaries.swift:150`), so the five steps have run in sequence
  over one image only in the hosted loader
  (`tarwin-loader/hosted`, used by
  `tessera/build/tarwin-hosted/Sources/TarwindKernel/LaunchImage.swift`),
  the W1 bootstrap (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/ProcessImages.swift`)
  and the execution probe above.
  Since LD-127 the part of `prepareProcess` that is the loader's and the
  protected data's is written once for a native kernel, allocation-free:
  `tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ImageInstance.swift`
  (`makeExecutable`, `codePageFault`, `unloadInstance`, `prepareProcess`,
  `discardProcess`) over the memory-manager boundary `ImageInstanceMemory`;
  tests `tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageInstanceTests.swift`.
  Since LD-134 that boundary has its conformer over the memory manager:
  `tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageInstanceMapping.swift`
  (`ImageInstanceMapping`, `populateImageCode`; one sealed `Code` object
  per instance, every page proved on its way in, shared by the processes
  that load it), tested over `TarwinMM`'s own object space and address
  spaces in
  `tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageInstanceMappingTests.swift`.
  Since LD-135 the data half is there too:
  `tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageInstanceData.swift`
  (`ImageInstanceData`: one template object per instance made from the
  authenticated file, a copy-on-write clone of it per process, the
  loader's writes through a staging buffer with only changed pages
  written back), tests
  `tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageInstanceDataTests.swift`
  and `ImageInstanceDataBenchmarks.swift` beside it.
  Since LD-136 the two halves and the protected record are used in one
  order by one function, with the undo of a load that stops part-way:
  `tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageInstanceLoad.swift`
  (`KernelProtectedData.loadProcess`, `unloadProcess`; the first process
  names and marks the instance, a later one shares its record and code),
  tests `ImageInstanceLoadTests.swift` and `ImageInstanceLoadBenchmarks.swift`
  in the same test directory. The binding installers have in-place forms
  for the staging buffer (`bindPlainImageInPlace`,
  `tarwin-loader/Sources/TarwinLoader/PlainImageBindingInstallation.swift`;
  `bindArmImageInPlace`, `ArmImageBindingInstallation.swift`); each is
  tested against its full installer in
  `tarwin-loader/tests/TarwinLoaderTests/PlainImageBindingInstallationTests.swift`
  and `ArmImageBindingInstallationTests.swift`.
  No kernel composition supplies its `ImageMemoryMachine` or
  `ImageDataMachine` (storage read, translation revocation, object
  destruction) or calls these yet: the linked kernel stops before process
  creation. `loadProcess` is tested with a relative rebase as the
  loader's writes. The binding installers run inside it through
  `KernelProtectedData.loadBoundProcess`, and an executable's launch
  (plan, load, binding, entry check, entitlement record) is
  `launchExecutable`, undone by `endLaunchedProcess`
  (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageProcessLaunch.swift`,
  decision LD-137; binders `ArmImageBinder` over `bindArmImageInPlace`
  and `PlainImageBinder` over `bindPlainImageInPlace`). Tests
  `ImageProcessLaunchTests.swift` and `ImageProcessLaunchBenchmarks.swift`
  in the same test directory run the aarch64 binder over a signed image
  with loader records (relative and authenticated relocations, a feature
  byte, empty trap and unwind tables); `PlainImageBinder` compiles for
  all three targets but no hosted test runs it (the hosted world is
  aarch64), and the `planMismatch` and `noEntry` outcomes have no test
  (no admitted image reaches them).
  (Read against the source at 3564 and stands: the five functions are at
  `ImageInstance.swift:82`, `:113`, `:154`, `:189` and `:206`; the
  sources naming `ImageInstanceMemory` were then that file and its test,
  and since LD-134 also `TarwinLoaderMemory`; tests not run.)
- Gaps: §7.4: no kernel path creates a `SealedCodeObject` or assigns the
  role yet; the hosted loader still carries its own sealed-code model
  (`HostedImageCache.entry` in
  `tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/Loader.swift`),
  though with `HostedImageLoader(space:cache:codeSigning:)` the bytes it
  seals are the ones protected page-in prepared (LD-124).
  §7.6 ("The direct
  map, the allocator's regions and the per-CPU areas are randomized
  separately at startup"; also §13.14): the linked kernel draws four
  startup ranges (direct map, allocator, per-CPU, kernel stacks), each from
  its own draws of a ChaCha stream keyed from the boot seed
  (`tarwin-image/Sources/TarwinImage/KernelStartupRandomization.swift:90`
  `KernelStartupLayout`, called from
  `tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift`
  `bootstrapAtVirtualBase`, IM-014) and maps the direct map at its drawn
  base. Until 2604 only the direct map was mapped. Since the memory stage
  of 2604 (IM-017, IM-018) the drawn kernel-stacks and per-CPU ranges are
  used: the first thread's stack and the boot processor's exception stack
  are installed at the drawn base of the kernel-stacks range and its
  control block at the drawn base of the per-CPU range
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:308`),
  and `tarwin-mm`'s `KernelAddressLayout` is given the four drawn ranges
  and the image (`MemoryStage.swift:228`). Gap: the allocator range is
  still a reservation, since no kernel heap is started in it (§14).
- Re-read at 5653, clause by clause, caller by caller. A caller is a
  source outside `tarwin-loader/Sources/TarwinLoader` that is not a
  test, a fuzz target or a benchmark.
  - §7.1 rules 1 to 3 stand as cited above. Rule 2 ("`PT_GNU_RELRO`
    covers relocated read-only data; `PT_TLS` holds the TLS template"):
    `ImageRelroCursor.swift:19`, `ImageRelroSealPlan.swift:26`,
    `TLSTemplate.swift:49`. Rule 4 ("The sections are those of TVISA.md
    section 18.2"): `validSectionInventory`
    (`tarwin-loader/Sources/TarwinLoader/ELFSections.swift:52`) refuses a
    section whose name is not one of 25 (`tesseraSectionBit`, `:20`).
    Twenty are the names of TVISA.md §18.2; the other five are
    `.tirload`, `.note.tessera`, `.dynsym`, `.dynstr` and `.tirinit`
    (LD-046, LD-060, LD-098). The rule now names `.tirload` (TW-047);
    the other four are open question 35. The order §18.2 gives the
    sections is not checked by this function.
  - §7.1, the notes. Note 1 ("BLAKE3-256 of the image without its
    signature"): `nativeSigningID` (`HybridEnvelope.swift:1`) hashes the
    file with the build identifier zeroed and the two signatures left
    out; the certificate chain is inside the hash. Note 2 ("over the
    build identifier, the train, the CPU target and the entitlements"):
    `nativeSigningMessage` (`HybridEnvelope.swift:56`) writes a domain
    string and exactly those four, the last three with their lengths.
    Note 4: nine bytes, three trains (`TrainAdmission.swift:87`). Note
    6: required when the caller says the image is finalized and refused
    otherwise (`ELF64.swift:170`). Note 7: two bytes, profile and kind.
  - §7.2 step 1. `nativeImageExecutionAdmission`
    (`ExecutionAdmission.swift:82`), the one function that makes the
    whole decision of steps 1 and 2 with the codes `TIR-RT-0400` to
    `0402` and `TVISA-RT-0002` and `0004`, has two callers: the
    conformance guest (`conformance/guest/Sources/GuestCases/Loader.swift`)
    and the fixture maker of the execution probe
    (`tarwin-loader/Sources/ProbeFixture/main.swift`). The parts have one
    more: `tarboot`, for the kernel and the boot set
    (`trainNoteIsAdmitted`, `targetFeatureSetIsSupported`,
    `targetSVecIsAdmitted` at
    `tarboot/Sources/Tarboot/KernelPlacement.swift:126`, and
    `BootSetNativeImages.swift`; revocation at
    `tarboot/Sources/Tarboot/Signing/KernelImageAuthentication.swift`).
    **Gap:** no kernel calls any of them for an image it loads into a
    process. The hosted kernel has its own admission
    (`tessera/build/tarwin-hosted/Sources/TarwindSigning/Admission.swift:40`):
    one pinned debug key and no certificate chain or revocation list,
    where `TarwinHosted.md` HS-009 has `tarwind` verify "the
    signature, train, CPU features and entitlements (Tarwin.md section
    7.2)"; and its train check is a comparison of the note's first six bytes with the literals
    `26.11.1` and `26.11.2` and a refusal of an expiry before `26.11.1`
    (`Admission.swift:67`), not `trainNoteAdmission` against a running
    train, so it reports neither `TIR-RT-0400` nor `TIR-RT-0402` and
    will refuse every image of a later train.
  - §7.2 step 2: mechanism as cited; callers are those of step 1. The
    hosted kernel compares the target note with the W0 baseline
    (`Admission.swift:70`).
  - §7.2 step 3, clause by clause.
    "Maps segments with randomized placement (section 13.9)":
    `ImagePlacementSpace` (`ImagePlacement.swift:26`; the window
    `2^32` to `2^43` of Appendix A.2 and the 2^28 positions of §13.9 at
    `:2`, `:3`) is used by `tarwin-loader/w0/Sources/TarwinW0Verify/UserPlacement.swift:61`
    only; the hosted loader draws with its own
    `HostedImagePlacement.choose`
    (`tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/Placement.swift:23`).
    `loadProcess` takes the base from its caller (`ImageProcessTarget.base`),
    and it has none.
    "binds imports eagerly against the images already loaded or the
    frameworks it loads in turn": `ProcessImageSet.load`
    (`ProcessImageSet.swift`, LD-142) opens each framework a process
    does not hold before the image that imports it, resolves, installs,
    binds and registers it (step 4), refuses a cycle, a missing module
    (`TIR-RT-0200`) and a misnamed one, and on any refusal removes what
    the load installed and closes every image once (tests
    `ProcessImageSetTests`, scale `ProcessImageSetBenchmarkTests`;
    inside the embedded no-allocation gate, which specializes it over
    the installer of `embedded-probes/ProcessImageSetProbe.swift`).
    Its installer over the image cache and the memory manager is
    `ProcessImageMemoryInstaller`
    (`loader-memory/Sources/TarwinLoaderMemory/ProcessImageInstall.swift`,
    LD-143): `open` holds the framework's cache instance, `install`
    places, reserves the TLS block and binds through `loadBoundProcess`
    or `launchExecutable`, and a refusal leaves nothing (tests
    `ProcessImageInstallTests`, scale `ProcessImageInstallBenchmarks`;
    inside the loader-memory embedded check).
    **Gap:**
    nothing implements its `ProcessImageProvider` outside tests: no
    kernel composition finds a module by name, admits it and draws its
    placement, so the hosted loader still loads the group its caller
    hands it (`Loader.swift:159`, `loadGroup`) and resolves through a
    closure.
    `planEagerImageLoadOrder` (`ImageDependencyPlan.swift:80`), which
    orders a group known in advance, has no caller.
    The binding itself is `ImageModuleTable` (`ImageModuleTable.swift`,
    LD-141): a process's modules by name, `ImageImportScan` naming each
    framework still to load and reporting a cycle, and `resolve`
    turning every import record into its address through the module's
    `ImageExportIndex` (`ImageExportIndex.swift`) after the RIDL link
    check, kind and type-tag checks, each refusal `TIR-RT-0200`
    (tests `ImageImportBindingTests`, scale
    `ImageImportBindingBenchmarkTests`; inside the embedded
    no-allocation gate). Its output is the `importAddresses` of
    `PlainImageBinder` and `ArmImageBinder`. **Gap:** the module table
    is owned by `ProcessImageSet`, which no kernel composition holds,
    and none builds an index when it caches an image instance, so
    outside tests the addresses still come from the hosted resolver
    closure.
    Read against its sources at 7431; it stands: outside
    `tarwin-loader`'s two files and `ImageImportBindingTests.swift`
    no source names `ImageModuleTable` or `ImageExportIndex`. Tests
    not run here.
    "fills runtime and dispatch slots and the feature table, signs code
    pointers in storage form with the process's keys (aarch64)": the
    appliers are reached through `bindPlainImageInPlace` and
    `bindArmImageInPlace` only, and those have no caller (the `writes`
    argument of `loadProcess` is where one would be).
    `StoragePointerSigner` (`AuthenticatedRelocations.swift:2`) is
    conformed to by the conformance guest
    (`GuestCases/Loader.swift:31`, the machine's own `pacia`) and the
    execution probe; no source signs with the keys of a process object.
    "lays out static TLS (TVISA.md section 19.2)": `StaticTLSLayout`
    (`StaticTLSLayout.swift:15`), `reserveInitialImageTLS` and
    `reserveLateImageTLS` (`ImageTLSReservation.swift:48`, `:97`),
    `initializeTLSBlock` (`TLSTemplate.swift:86`). The binders take an
    image's reservation, and `ProcessMainThreadArea.make`
    (`loader-memory/Sources/TarwinLoaderMemory/MainThreadArea.swift`,
    LD-140) builds a new process's main-thread control block and
    static TLS area over the memory manager from the layout and the
    process's relocated templates (hosted tests
    `MainThreadAreaTests`, both block directions). **Gap:** no kernel
    composition calls it (no `ProcessLaunchMachine` conformer uses
    the loader), and nothing copies a later image's template into the
    surplus of threads that already exist (TVISA.md section 19.2).
    "and then makes relocated data read-only": `planImageLoadProtections`
    is called by `TarwinLoaderKernel` and `TarwinLoaderMemory`
    (`ImageInstanceLoad.swift`, step 5 of its order), which stand as
    described above.
  - §7.2 step 4 ("Registers the image's trap-site table and unwind
    tables with the process"): both installers return an
    `ImageLoadRegistration` (`ImageLoadRegistration.swift:10`: exception
    tables, initializer plan, system-call range, GPU entry count) for
    "the process owner". **Gap:** no source outside the loader reads
    one; `loadProcess` takes a closure that returns `Bool`, so the
    registration its writes produce has nowhere to go, and no process
    object holds trap-site or unwind tables. The hosted loader keeps
    trap addresses for its own rewriting
    (`TarwinLoaderHosted/TrapSites.swift`).
    Since LD-139 the registration has a place:
    `ProcessImageTables`
    (`tarwin-loader/Sources/TarwinLoader/ProcessImageTables.swift`), one
    per process over records the kernel pins, sorted by address.
    `register` keeps what `loadBoundProcess` returns
    (`ImageBoundProcess.registration`) at the image's placement;
    `trapCode(at:)` answers the code of a trap instruction at a program
    counter by two binary searches (`ImageTrapCursor.code(at:)`,
    `ImageExceptionTables.swift`), `unwindTables(containing:)` the
    image's unwind sections at their final addresses, and
    `systemCallRange` the one interval of §10.1; `withdraw` removes an
    image. Tests `ProcessImageTablesTests` (six), benchmark
    `LoaderScaleBenchmarkTests.testTrapSiteLookupIsLogarithmicInImagesAndSites`;
    compiled allocation-free for the three targets by
    `check-loader-core-embedded.sh`. **Gap, narrowed:** no process
    object owns a `ProcessImageTables`, no trap path of a kernel calls
    `trapCode(at:)` to make a `tirTrap` exception
    (`tarwin-task/Sources/TarwinTaskCore/ExceptionRouting.swift:15`), and
    no system-call entry reads `systemCallRange`.
  - §7.2 step 5 ("Runs initializers in priority order on the process's
    main thread ... or on the loading thread"): `inspectImageInitializers`
    (`ImageInitializers.swift:102`) and `ImageInitializerPlan` (`:40`).
    Across a process's images `ProcessImageSet.nextInitializer(on:)`
    gives them in load order, each image's by priority, and makes a
    caller of the other context wait (LD-142). **Gap:** nothing takes
    a record from it and runs it, in any kernel. §7.3 lists no table for
    initializers; the loader reads them from `.tirinit` (open question
    35).
  - §7.2, last paragraph ("the kernel caches verified,
    relocated-read-only-ready images per train"): `ImageInstanceCache`
    (`loader-memory/Sources/TarwinLoaderMemory/ImageInstanceCache.swift:58`,
    decision LD-138) keeps one instance (`ImageInstanceStorage`) per
    running train and build identifier, indexed by `ImageSharingCache`
    (`ImageSharingCache.swift:50`, key `ImageSharingKey`,
    `ImageSharing.swift:9`). `acquire` (`:115`) finds or makes the
    instance and reserves the load's attachment; its hold carries the
    storage and train word `loadProcess`, `loadBoundProcess` and
    `launchExecutable` take; `release` (`:151`) gives the hold back and
    evicts the instance with its last one. Tests
    `ImageInstanceCacheTests` (two processes share one instance's code
    pages and record; another image or train is another instance; last
    unload evicts; refused load leaves nothing; full cache and full
    table refuse), benchmark `ImageInstanceCacheBenchmarks`. **Gap:**
    no kernel composition owns a cache and calls it from
    `ProcessLaunchMachine.prepareProcess`; hosted tests are its only
    caller. An image is cached while a load holds it and not after
    (LD-138), so a train's images are verified again once no process
    has them.
  - §7.3: stands as cited. The system-call range cited there
    (`SystemCallRange.swift`) is §10.1's, not a table of §7.3; it is
    computed inside the installers and returned in the registration of
    step 4, so it has no reader either.
  - §7.4 ("Only the loader, the hypervisor ... and memory objects
    sealed by the compile service ... produce executable mappings"): the
    rule a mapping is checked by is `permitsMapping`
    (`tarwin-mm/Sources/TarwinMM/Mapping.swift:40`): execute only with
    read, only on a sealed code object, never with write. The gap
    stands: `CompileServiceRole`, `SealedCodeObject` and
    `sealedCodePageIn` are named by no source outside
    `tarwin-security/Sources/TarwinSecurity/CompileService.swift` and
    `SealedCodePaging.swift`.
  - §7.5 ("with no relocations other than relative relocations applied
    by `tarboot`"): `tarboot` refuses a kernel image whose loader
    records hold anything but the relative table
    (`tarboot/Sources/Tarboot/BootLoader/TargetValidation.swift:99`,
    called at `KernelImageInstallation.swift:53`), and the image linker
    produces none (IM-001). Present, and run at every boot of the
    composed kernel.
  - §7.5 and §7.6, `tarboot`'s own copy. `tarboot` does not link
    `TarwinLoader`: it carries a copy of eighteen of its files in
    `tarboot/Sources/Tarboot/BootLoader/` (BO-025). Compared by script
    at 5653, eight are byte for byte the loader's, seven differ and three
    exist only there.
    Three differences are checks the loader has gained and the copy has
    not: a `PT_NOTE` header must carry virtual address 0
    (`tarwin-loader/Sources/TarwinLoader/ELF64.swift:153`; the copy's
    `ELF64.swift:147` does not ask); every dispatch set must have a
    member without features (`LoaderRecords.swift:170` to `:180`; absent
    from the copy); and `.tirinit` is a known section
    (`ELFSections.swift:45`; absent from the copy's list). The first
    two make `tarboot` accept what the kernel's loader would refuse;
    the third makes `tarboot` refuse a boot-set image that has
    initializers (`BootSetNativeImages.swift:22` inspects every native
    member with the copy). None touches a kernel image, which has no
    dispatch set and no initializer section. Recorded as drift between
    two implementations of §7.1 that no test compares.
  - §7.6: stands as cited (`KernelPositions`,
    `tarboot/Sources/Tarboot/Placement.swift:58`; the physical draw is
    `physicalBase`, `:100`, uniform over every aligned start of
    ordinary RAM).
  - Status stays Mechanism: every rule has code and host tests, and the
    rules of §7.5 and §7.6 run on the three targets at each boot; the
    five steps of §7.2 run in a kernel only in the hosted one, with its
    own admission and its own loader.

### §8 The Swift kernel profile — Partial

- §8.1 rule 1 (`TARWIN-K0003`): `kcore/Sources/KernelProfileCheck/UnsafeCheck.swift`
  refuses an `unsafe` expression with no `// Invariant:` comment on it, its
  statement or an enclosing block up to the function. kcore is compiled with
  strict memory safety, so every unsafe construct in it is written `unsafe`,
  and `kcore/tests/check-kernel-profile.sh` holds all of them to the rule.
  `tarwin-arch-aarch64`, `tarwin-arch-x64`, `tarwin-arch-rv64` and
  `tarwin-time` are each held to the same rule by
  their own `tests/check-kernel-profile.sh`, as are `tarwin-sync`,
  `tarwin-object` and `tarwin-syscall` (decisions SY-019, SY-020, OC-003,
  EX-131). Since 2913 `tarwin-mm` is held to it too
  (`tarwin-mm/tests/check-kernel-profile.sh`, decision MM-199: record
  storage is reached through the checked `RecordTable` and `RecordCell`
  of `tarwin-mm/Sources/TarwinMM/RecordTable.swift`, so the remaining
  `unsafe` sites are the initializers taking storage, raw page and heap
  bytes and pointers passed through). Run here at 2973: it
  passes ("TarwinMM kernel profile holds"). To do: the other kernel packages are not
  yet compiled with strict memory safety, so their unsafe constructs are not
  yet written `unsafe`.
- §8.1 rule 2: save and restore brackets exist per architecture
  (`tarwin-arch-{aarch64,x64,rv64}/Sources/*/KernelFloatingPoint.swift`);
  the stage-0 objects are built for general registers only
  (`tessera/build/tarwin-stage0/kernel-object.sh:9`). The kernel profile check
  (`kcore/Sources/KernelProfileCheck/ContextCheck.swift`, `floatingPointDiagnostics`)
  refuses a floating-point or vector type in a function not marked
  `@_semantics("tarwin.floatingpoint")` (decision KC-020); kcore passes it.
  The same gates also check the machine code (decision KC-023): kcore and
  `tarwin-arch-aarch64`, compiled as kernel objects (`-Xcc -mgeneral-regs-only`),
  name no floating-point or vector register in any instruction and carry no
  unwind tables (rule 4); a fixture compiled without the restriction is
  refused (`kcore/tests/check-kernel-profile.sh`).
  `tarwin-arch-x64/tests/check-kernel-profile.sh` does the same for x64
  objects (no SSE or MMX, no red zone: no x87, MMX, SSE, AVX or mask register
  and no store below the stack pointer, decision AX-046) and
  `tarwin-arch-rv64/tests/check-kernel-profile.sh` for rv64 objects
  (`rv64imac`, integer calling convention, decision AR-050).
- **Gap, §8.1 rule 2** ("Everything else is compiled for general-purpose
  registers only, so no other kernel code can touch floating-point or
  vector state"), found at 3778: the gates above compile each package
  their own way, and the linked kernel is not compiled that way.
  `tessera/build/tarwin-kernel/build-kernel.sh` passes aarch64 modules
  `-Xcc -mbranch-protection=bti` and `-Xcc -mstrict-align` and x64 modules
  `-Xcc -fcf-protection=branch` (lines 43, 178 and 53), with no
  `-mgeneral-regs-only` and no `-mno-sse`, where the stage-0 objects have
  both (`tessera/build/tarwin-stage0/kernel-object.sh:9`, `:10`). Built
  here at 3778 (`build-kernel.sh aarch64`, `TARWIN_KERNEL_PARTIAL=1`,
  `TarwinNet` excluded as in Overall 1): every one of the 45 module
  objects names a floating-point or vector register in some instruction,
  and in the linked image (`tarwin-kernel-aarch64.elf`, 19,060
  instructions) 26 compiled Swift functions do so in 184 instructions,
  outside the entry assembly's own save and restore routines. They are
  ordinary kernel code with no bracket: `exceptionDispatch` clears a
  record with `movi v0.2d` and `stp q0, q0`, `kernelMemoryFill` and
  `kernelMemoryCopy`, `panicSequence`, `takePages` (a population count
  through `cnt v0.8b`), the boot table installer and the ChaCha stream.
  None is marked `@_semantics("tarwin.floatingpoint")`; the compiler
  chose the registers, which is what the rule's second sentence forbids.
  The image boots because nothing yet runs a user thread whose state
  these would overwrite, and the aarch64 exception entry
  (`tarwin_vector_common`) stores q0 to q31 on every exception, which is
  not the lazy save of §12.10 either. The x64 image was not disassembled
  here; its flags are as stated. rv64 Swift modules are compiled
  `rv64imac`, which has no floating-point registers.
- §8.1 rule 3 (`TARWIN-K0001`): contexts are declared with
  `@_semantics("tarwin.context.any")` and `@_semantics("tarwin.context.sleepable")`
  (decision KC-020) and checked on the compiler's SIL by `tarwin-kernel-check`
  (`kcore/Sources/KernelProfileCheck/ContextCheck.swift`): direct calls,
  closures, protocol requirements and their witnesses, class methods, function
  values, C and assembly symbols, and construction of
  `KernelAllocationContext.sleepable` (decisions KC-021, KC-022). Every kcore
  function declares its context and `kcore/tests/check-kernel-profile.sh` proves
  each refusal on a fixture and holds kcore to the rule;
  `tarwin-arch-aarch64/tests/check-kernel-profile.sh` holds the aarch64
  package, compiled for Embedded aarch64 together with kcore, to it (assembly
  routines state their context on their Swift declaration, decision AR-044).
  `tarwin-arch-x64/tests/check-kernel-profile.sh` and
  `tarwin-arch-rv64/tests/check-kernel-profile.sh` hold the x64 and rv64
  packages to it the same way, each compiled for its Embedded target
  together with kcore (decisions AX-046, AR-050).
  `tarwin-time/tests/check-kernel-profile.sh` holds the time package to rules
  1 to 5 as compiled for each of the three ISAs (decision TS-103).
  `tarwin-sync/tests/check-kernel-profile.sh` holds `TarwinSync` to rules 1
  to 5 the same way, compiled with strict memory safety (decision SY-019).
  `tarwin-object/tests/check-kernel-profile.sh` does the same for
  `TarwinObject` (decision OC-003).
  `TarwinSyncObjects` is held by the `tarwin-sync` script (decision SY-020),
  and `tarwin-syscall/tests/check-kernel-profile.sh` holds `TarwinABI`,
  `TarwinSyscall` and the three provider modules (decision EX-131); its
  `channel-calls` and `first-entry` packages are not yet run through it.
  `tarwin-sched/tests/check-kernel-profile.sh` holds `TarwinSched`, compiled
  for each of the three ISAs with the `TarwinTime` functions it calls.
  To do: the other kernel packages (`tarwin-mm`, `tarwin-boot`,
  `tarwin-ipc`, `tarwin-loader`, `tarwin-security`, `tarwin-device`,
  `tarwin-block`, `tarwin-net`, `tarwin-gpu`, `tarwin-power`, `trfs`,
  `tarwin-hv`, `tarwin-probe`, `tarwin-trace`, `tarwin-image`,
  `tarwin-update`, `tarwin-task`) declare no contexts
  (no `tarwin.context` attribute in any of their sources at 2501) and are
  not run through `tarwin-kernel-check`. `tarwin-net/check-kernel-profile.sh`
  is a different gate with the same name: it compiles the converted files
  with `-no-allocations` (NET-036) and checks no context, `unsafe` or
  floating-point rule.
  Rechecked at 2501: `tarwin-panic/tests/check-kernel-profile.sh` holds
  `TarwinPanic` and `TarwinPanicEntry` to rules 1 to 5, compiled with
  `-strict-memory-safety` for each of the three ISAs (`:41`), so the
  package is no longer in the list above. Eleven packages have a script
  of that name (kcore, the three architecture packages, `tarwin-time`,
  `tarwin-sched`, `tarwin-sync`, `tarwin-object`, `tarwin-syscall`,
  `tarwin-panic`, and `tarwin-net`'s compile gate).
- §8.1 rule 5 and §8.3 ("The build computes the maximum stack depth of every
  path from the call graph and fails if any exceeds 80% of its stack
  (`TARWIN-K0002`)"): the analysis is `kcore/Sources/KCore/StackAnalysis.swift:11`.
  Each architecture's `tarwin-stack-depth-*` tool builds its input from the
  linked image (decisions AA-041, AX-040, AR-043). On aarch64
  `tarwin-arch-aarch64/tests/check-stack-depth.sh` holds an image of compiled
  Swift to the budget: the live-translation probe, which is the architecture
  package and kcore as Embedded Swift kernel objects linked in the upper half
  with the entry assembly (decision AA-045).
  `tarwin-arch-x64/tests/check-stack-depth.sh` does the same for x64 with its
  live-translation probe image (decision AX-047).
  `tarwin-arch-rv64/tests/check-stack-depth.sh` does it for rv64 the same
  way (decision AR-051).
  Recursion through a call cycle is accepted only when every function of
  the cycle states an `activations` bound, and is charged each frame times
  its bound (decision KC-026). The aarch64 tool resolves symbol aliases and
  proves compiler jump tables from the image (decision AA-051), so it reads
  the linked aarch64 kernel: on an image linked without the modules that
  fail the kernel-profile compile it needs the entry assembly's annotations
  plus one fact only the composition knows, `calls
  tarwin_aarch64_thread_entry <first thread entry> tarwin_kernel_thread_exit`.
  At 2583 the aarch64 kernel build does this (decision AA-052):
  `tessera/build/tarwin-kernel/build-kernel.sh` runs the tool on the link
  with the entry assembly's annotations and
  `tessera/build/tarwin-kernel/stack-depth-aarch64.annotations`, and the
  build fails on `TARWIN-K0002`. Rebuilt here with
  `TARWIN_KERNEL_PARTIAL=1` (`TarwinHV`, `TarwinHVCalls` and `TarwinNet`
  excluded): 2,960 of 32,768 bytes, deepest from the physical entry, 241
  functions. Gap: the x64 and rv64 kernel builds are not checked and say
  so; `tarwin-stack-depth-x64` on the linked x64 kernel refuses indirect
  jumps in compiled Swift (compiler jump tables it does not prove). The
  figure is of an image that idled after its established stage; the image
  of 2604 idles after its memory stage and **fails this check** when
  rebuilt: `KernelAddressLayout.insertNode`
  (`tarwin-mm/Sources/TarwinMM/KernelAddressSpace.swift:133`) recurses
  with no `activations` bound, so `build-kernel.sh aarch64` stops on
  `TARWIN-K0002` and no depth figure exists for it (Overall 1). The
  check does what §8.3 asks of it; the composition has not been made to
  pass. (It passes since 2746, MM-198: rebuilt in round 17 at 2750 to
  2781, 3,248 of 32,768 bytes, deepest from `tarwin_aarch64_thread_entry`,
  289 functions, `TarwinNet` alone excluded; Overall 1.) Code the link
  discards is not measured. `build-kernel.sh` does not run
  `tarwin-kernel-check`, so rules 1 and 3 hold in the image only for the
  packages their own scripts hold to them.
- §8.2: `kcore` has the listed pieces (`kcore/Sources/KCore/`: intrusive
  lists, trees, locks, atomics, per-CPU, checked arithmetic, allocator).
  "Only the Embedded Swift core library is linked into the kernel": the
  memory routines that library and compiled Swift call (`memcpy`, `memmove`,
  `memset`, `memcmp`, `bcmp`) are the kernel's own on aarch64,
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Memory.S` (decision
  AR-045), run on QEMU with alignment checking on by
  `tarwin-arch-aarch64/tests/MemoryRoutinesProbe/run.sh`; x64 and rv64 have
  the same five in `tarwin-arch-x64/Sources/TarwinArchX64Asm/Memory.S`
  (decision AX-044) and `tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Memory.S`
  (decision AR-047), each run on QEMU by its package's
  `tests/MemoryRoutinesProbe/run.sh`. The linked kernel uses them since
  AA-057: `tessera/build/tarwin-kernel/build-kernel.sh` assembles and links
  the architecture's `Memory.S` and the composition's Swift copies are
  gone. Run for this
  request: the aarch64 image builds, passes its stack-depth check and
  `boot-check.sh aarch64` reaches the memory stage with 0 exceptions; the
  rv64 and x64 images link with the five routines defined once (their
  stack-depth check fails on `tarwin-panic` and `tarwin-trace` symbols the
  composition's annotation files for those two architectures do not
  cover, none of them a memory routine; rv64 reports the same 13 errors
  built without this change). To do: the stage-0 build, the
  conformance guest and three probes still carry their own Swift copies
  instead of linking these.
- §8.3 sizes, at 2532: thread stacks of 32 KiB on aarch64 and 24 KiB on
  x64 and rv64, each checked with the guard page below it and shadow-stack
  storage beside it
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelThreadStack.swift:14`,
  `tarwin-arch-x64/Sources/TarwinArchX64/KernelThreadStack.swift:11`,
  `tarwin-arch-rv64/Sources/TarwinArchRv64/KernelThreadStack.swift:12`);
  per-CPU exception stacks of the same size (`ExceptionStack.swift:11` on
  aarch64, `:12` on x64).
  At 2533 the hosted machine models both kinds of shadow stack
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ShadowStack.swift`,
  decision AH-024): a kernel one of one eighth of the kernel stack between
  two guard pages, held by one context at a time, and user ones as pages
  ordinary stores cannot write (§11.3 rule 2); a wrong return address is
  the shadow-stack exception, running off an end is the page fault at the
  guard. Host code itself is not protected by one, and the port reports the
  feature absent. Tested by
  `tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/ShadowStackTests.swift`.
- §8.4: per-CPU base `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:65`
  (`TPIDR_EL1`); on x64 the kernel `GS` base, exchanged by `swapgs` at entry
  (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:370`, `:1247`); on rv64
  `tp` exchanged with `sscratch` at entry
  (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:359`, `:365`);
  `kcore/Sources/KCore/PerCPU.swift`.
- §8.1 recounted at 2532: the packages whose sources declare contexts are
  kcore, the three architecture packages, `tarwin-time`, `tarwin-sched`,
  `tarwin-sync`, `tarwin-object`, `tarwin-syscall` and `tarwin-panic`, as at
  2501; the seventeen others still declare none. `tarwin-power` has four
  scripts named `check-*-profile.sh` (calls, devices, energy, policy); like
  `tarwin-net`'s they compile the module for the three ISAs with
  `-no-allocations` and run no `tarwin-kernel-check`, so they prove that the
  module compiles as Embedded Swift without implicit allocation (§8.2),
  not rules 1 to 3 of §8.1.
  `tessera/build/tarwin-kernel/build-kernel.sh` still runs neither
  `tarwin-kernel-check` nor a `tarwin-stack-depth-*` tool.

- §8.3 at 2902 (decision AX-052, not rebuilt here): the x64 and rv64
  kernel builds now run the stack-depth step too.
  `tessera/build/tarwin-kernel/stack-depth-x64.annotations` and
  `stack-depth-rv64.annotations` exist, which is what turns the step of
  `build-kernel.sh` on (`:223`; without the file it prints "stack depth
  NOT CHECKED", `:236`), against 80% of the 24 KiB stack; the rv64 tool
  proves compiler jump tables from the image
  (`tarwin-arch-rv64/Sources/TarwinStackDepthRv64/JumpTable.swift`), and
  the x64 kernel is compiled without jump tables, so its tool still
  refuses any indirect jump in compiled code. This closes the gap "the
  x64 and rv64 kernel builds are not checked" recorded above at 2583, as
  far as the files show; the two images were not relinked for this
  entry. The Overall 3 phrase "stack-depth checks ... are not run on the
  linked image" is out of date for all three architectures. The two
  recursive AVL inserts of `TarwinMM` are admitted with a stated limit
  of 96 activations, which is a bound the annotation states and the
  tool does not prove.

- Re-read at 5156, clause by clause, caller by caller. The aarch64
  kernel image was rebuilt here (`build-kernel.sh aarch64`,
  `TARWIN_KERNEL_PARTIAL=1`; `TarwinNet` alone is excluded, as before)
  and disassembled; it was not booted, since `boot-check.sh` needs QEMU
  10.1 and this machine has 6.2. No `check-kernel-profile.sh` was run in
  this round. What the entries above record still holds where this entry
  does not say otherwise:
  - §8.1 rule 2 ("Floating-point and vector types appear only in
    functions marked `@KernelFloatingPoint`, which bracket their use
    with the scheduler's lazy state save"). **Gap:** the rule has a
    checker and no subject. No source of any package marks a function
    `@_semantics("tarwin.floatingpoint")`: the string occurs in the
    checker (`kcore/Sources/KernelProfileCheck/ContextCheck.swift:17`)
    and in its fixture and test only. The three ports' brackets,
    `saveArmKernelFloatingPointState` and
    `restoreArmKernelFloatingPointState`
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelFloatingPoint.swift:33`,
    `:47`), `saveX64KernelFloatingPointState` and its restore
    (`tarwin-arch-x64/Sources/TarwinArchX64/KernelFloatingPoint.swift:32`,
    `:45`) and `saveRv64KernelFloatingPointState` and its restore
    (`tarwin-arch-rv64/Sources/TarwinArchRv64/KernelFloatingPoint.swift:48`,
    `:62`), are named by no source but the file that defines them, test
    sources included. The scheduler's side of the bracket,
    `enterKernelFloatingPoint` and `leaveKernelFloatingPoint`
    (`tarwin-sched/Sources/TarwinSched/SchedulerHeart.swift:220`,
    `:243`), is called by the scheduler's tests and the conformance
    guest (`conformance/guest/Sources/GuestCases/Scheduling.swift:772`
    to `:807`, `PreemptionBound.swift:222`), which count depths and save
    no register; the hosted machine brackets its own model
    (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ThreadFrames.swift:507`,
    `:516`). So no kernel function uses floating point under a bracket,
    and nothing joins the scheduler's bracket to a port's.
  - §8.1 rule 2, second sentence: **the gap of 3778 stands, smaller.**
    `build-kernel.sh` still gives aarch64 modules `-Xcc
    -mbranch-protection=bti` and `-Xcc -mstrict-align` (`:43`, `:175`)
    and x64 modules `-Xcc -fcf-protection=branch` (`:53`), with no
    `-mgeneral-regs-only` and no `-mno-sse`; rv64 modules are
    `rv64imac_zicfilp1p0` (`:62`). In the image built here
    (`tarwin-kernel-aarch64.elf`, 18,488 instructions) a search of the
    disassembly for the register names `v`, `q`, `d`, `s`, `b` and `h`
    0 to 31 finds 195 instructions in 21 functions. Six are the entry
    assembly's own (`tarwin_vector_common`,
    `tarwin_aarch64_context_switch_common`, `tarwin_aarch64_fp_save`,
    `tarwin_aarch64_fp_restore`, `tarwin_aarch64_eret_frame`,
    `tarwin_aarch64_cpu_suspend`, 125 instructions); the other 15 are
    compiled Swift, 70 instructions (26 functions and 184 instructions
    at 3778): the memory-map carve of `TarwinMM` (`forEachUsableLeaf`),
    `processorFeatures`, `admitOwnPlacement`, `exceptionDispatch`,
    `establishPanicPath` and `establishMemory` of the composition,
    `panicSequence` and the record writer of `TarwinPanicEntry`,
    `PanicState.run`, `KernelImageMap.extents` and three specializations of
    `KernelBootTables` functions in `TarwinImage`, `takePages`, and the ChaCha
    stream's `fill`. None is marked for floating point. The x64 image
    was not built here.
  - §8.1 rule 3. The modules that declare contexts were recounted.
    Beside the ten packages of 2532, these now carry
    `@_semantics("tarwin.context…")`: `TarwinIPCKernel` (12 files of
    `tarwin-ipc/kernel`), `TarwinDeviceKernel` (10 files of
    `tarwin-device/kernel`), `TRFSKernel` (7 files of `trfs/kernel`),
    `TarwinGPUKernel` and `TarwinGPUDonation` (5 files of `tarwin-gpu`),
    `TarwinPowerKernel` (`power-kernel/Sources/TarwinPowerKernel/PowerSlab.swift`),
    `TarwinMM` (`RecordTable.swift`) and `TarwinMMPorts` (two files of
    `tarwin-mm/ports`). **Gap:** `tarwin-kernel-check` is run by twelve
    scripts and, of these, on `TarwinMM` alone: the scripts are
    those of kcore, the three architecture packages, `tarwin-time`,
    `tarwin-sched`, `tarwin-sync`, `tarwin-object`, `tarwin-syscall`
    (which also holds `TarwinCallKernel`, `TarwinUserCopy` and
    `TarwinWaitDonation`, `tests/check-kernel-profile.sh:93` to `:117`),
    `tarwin-mm`, and `tarwin-panic` twice (`tests/` and
    `faults/check-kernel-profile.sh`, the latter for
    `TarwinPanicFaults`). The native kernel packages have a
    `check-embedded.sh` each (`tarwin-ipc/kernel`, `tarwin-device/kernel`,
    `trfs/kernel`, `tarwin-gpu/gpu-kernel`, `tarwin-power/power-kernel`,
    `tarwin-loader/loader-kernel`, `tarwin-security/security-kernel`),
    which compiles the module for the three ISAs with `-no-allocations`
    and checks no context (so does `tarwin-mm/ports/check-embedded.sh`
    for `TarwinMMPorts`): the declarations of those seven modules are
    stated and unchecked, so an `@AnyContext` function of theirs that calls a sleepable one is
    refused by nothing. The packages with no context declaration in any
    source are now `tarwin-boot`, `tarwin-loader`, `tarwin-security`,
    `tarwin-block`, `tarwin-net`, `tarwin-hv`, `tarwin-probe`,
    `tarwin-trace`, `tarwin-image`, `tarwin-update` and `tarwin-task`,
    and the core modules of `tarwin-ipc`, `tarwin-device`, `tarwin-gpu`,
    `tarwin-power` and `trfs`. `tarwin-device`, `tarwin-gpu` and
    `tarwin-hv` each have a `check-profile.sh`, and `tarwin-power` two
    more (`check-acpi-profile.sh`, `check-firmware-profile.sh`), of the
    same compile-only kind as those of 2532.
  - §8.1 rule 1. The "To do" of the first item is narrower: strict
    memory safety is now on in the manifests of the three architecture
    packages, `tarwin-time`, `tarwin-sched`, `tarwin-sync`,
    `tarwin-object`, `tarwin-syscall` with its `providers`, `arch-copy`
    and `wait-donation`, `tarwin-panic/faults` and `record`, and the
    native kernel packages `tarwin-ipc/kernel`, `tarwin-device/kernel`,
    `trfs/kernel`, `tarwin-gpu/gpu-kernel` and `gpu-donation` and
    `tarwin-power/power-kernel`, and in the scripts of kcore,
    `tarwin-mm`, `tarwin-mm/ports` and `tarwin-security/ports`. The
    `// Invariant:` rule (`TARWIN-K0003`) is checked only where
    `tarwin-kernel-check` runs (above), so the native kernel packages
    write `unsafe` and are not held to the comment. **Unchanged:**
    `build-kernel.sh` compiles the image's modules without
    `-strict-memory-safety` (its flags are at `:89`) and runs no
    `tarwin-kernel-check`, so in the linked kernel rules 1 and 3 hold
    for the modules their own package's script holds to them and for no
    other.
  - §8.1 rule 4 ("the kernel is built without unwind tables"): the
    link discards them. `tessera/build/tarwin-kernel/kernel.ld:101`
    drops `.eh_frame` and `.eh_frame_hdr`, and the image built here has
    no `.eh_frame`, `.debug_frame` or exception-table section. `build-kernel.sh` passes
    the compiler no flag about the tables; the object gates of KC-023 check that for kcore
    and the architecture packages as they compile them.
  - §8.1 rule 5 and §8.3, the check: run here on the aarch64 link, it
    passes, "stack depth 3344 of 32768 bytes, deepest from
    tarwin_aarch64_thread_entry; 349 functions, 467 call edges" (3,248
    bytes and 289 functions at 2781). The step is at
    `build-kernel.sh:256`. The x64 and rv64 images were not relinked;
    section 34 has their state at 4862 (refused by this check).
  - §8.3 ("a shadow stack ... beside it"), in the linked kernel. The
    memory stage places the first thread's stack and the boot
    processor's exception stack as `KernelStackExtent`s, each a guard
    page, the data stack of the architecture's size and one page of
    shadow-stack storage
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:325`,
    `:328`; `tarwin-mm/Sources/TarwinMM/KernelStacks.swift:53`), and
    maps the data stacks only: the shadow storage "stays unmapped ...
    until the architecture's supervisor shadow stack is enabled over it"
    (`MemoryStage.swift:315`). **Gap:** nothing enables one over it. The
    x64 composition makes its contexts with `shadowToken: 0` ("Shadow
    stacks are not enabled in the boot window", `ArchX64.swift:119`) and
    `x64ActivateSupervisorShadowStack`
    (`tarwin-arch-x64/Sources/TarwinArchX64/ArchitecturalPrimitives.swift:327`)
    has no caller; on aarch64 `armWriteGCSControl` (`:407` of that
    package's `ArchitecturalPrimitives.swift`) has no caller, so no
    source turns GCS on for the kernel; the aarch64 and rv64 contexts
    are given the storage the link reserves in the image
    (`__tarwin_boot_shadow_stack`, 16 KiB, `kernel.ld:78`), which rv64
    divides into a trap lane and two thread lanes (`ArchRv64.swift:79`)
    and keeps using after the first thread moves to its placed stack
    (`Bootstrap.swift:268`). So the placed stack of the one thread the
    kernel runs has no shadow stack beside it on any architecture, and
    on rv64 the one in use is shared storage in the image with no guard.
    No kernel thread other than the first exists, so "Each thread" has
    one subject.
  - §8.4 ("Per-CPU variables are declared through `kcore`'s per-CPU
    storage type, which places them in the per-CPU block"). **Gap:**
    kcore has the types and nothing declares a variable through them.
    `PerCPUVariable` (`kcore/Sources/KCore/PerCPU.swift:5`),
    `PerCPUVariableOffset` and `PerCPUSectionLayout`
    (`PerCPULayout.swift:6`, `:47`) are named by no source outside kcore
    and its tests; the layout's own comment calls it "the exact
    architecture-independent boundary until that attribute is generated
    by the compiler". What the per-CPU block of the linked kernel holds
    is each architecture package's table of fixed word offsets
    (`ArmPerCPUExceptionLayout`, `X64PerCPULayout`, `Rv64PerCPULayout`),
    written by the composition (`ArchAarch64.swift:150` to `:156`,
    `ArchX64.swift:161`, `ArchRv64.swift:105`) into three pages mapped
    for the boot processor (`MemoryStage.swift:55`, `:336`). The base
    registers are as the entry of 2180 records. The page allocator's
    per-CPU state, the one other per-CPU structure the image has, is
    `PerCPUBuddySet` in the memory stage's own storage
    (`MemoryStage.swift:32`), indexed by processor and not in the
    block.
  - §8.2: unchanged. The link takes the composition's objects, the
    architecture's `Entry.S` and `Memory.S` and `Platform.S`, with
    `--no-undefined` and no library (`build-kernel.sh:243` to `:247`),
    so nothing but compiled Embedded Swift and the kernel's assembly is
    in the image.
- §8.3 ("a shadow stack ... beside it"), changed at 5274 (read at 5284).
  The 5156 re-read said the placed stacks' shadow-stack storage is
  mapped by nothing. Since the scheduler stage it is mapped, as ordinary
  writable data: the first thread's at
  `tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:354`
  and each created thread's in `createKernelThread`
  (`Scheduler.swift:133`, the second `mapFreshFrames`, `:151`). The README
  states the consequence itself: "Each kernel stack has its shadow-stack
  storage mapped as plain data: supervisor shadow stacks (GCS, CET,
  Zicfiss) are not enabled over it" (`README.md:96`). **The gap stands
  and has a second half:** the storage is now reachable by an ordinary
  kernel write, which a shadow stack's page protection exists to
  prevent; the x64 contexts are still made with `shadowToken: 0`
  (`ArchX64.swift:123`, `:126`, `:234`). The eight kernel threads of the
  stage are each one entry (`threadEntry`), so the stack-depth
  annotations charge every thread the same deepest path (IM-032);
  IM-032 also compiles rv64 without jump tables and ends x64 calls that
  do not return with a trap so the check can decide the image. The
  check was not rerun here.
  Since 6044 (read at 6045; the image was not rebuilt and the check not
  rerun here) the rv64 kernel is compiled with `-trap-unreachable` too
  (`tessera/build/tarwin-kernel/build-kernel.sh:70`, as x64 at `:56`), so
  on rv64 as well a function that ends in a call that does not return
  is not read as running into the one placed after it; the row of
  IM-032 says "On x64 and rv64". aarch64 has no such flag in the script.

- **Gap, new at 6700 (§8.1 rule 2; §1.4 rule 2):** `TarwinHV` no longer
  compiles in the kernel profile. Since HV-030 (the change of 6466)
  `tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift` builds two
  option sets from array literals (`:26`, `all`; `:50`, the empty set
  of `host`), and with `-O -no-allocations` the compiler refuses both
  ("cannot use allocating type
  '_ContiguousArrayStorage<X64GuestFeatures>' in -no-allocations
  mode"). Seen here at 6700 in the conformance guest's build for
  aarch64, which compiles each kernel module with the kernel's flags
  first (`conformance/guest/build.sh:208`) and, when that fails,
  compiles it over the guest's heap and names it (`:213`, `:274`). So
  HV-027's statement and the gate that keeps it
  (`tarwin-hv/check-profile.sh`, which uses the same flags) no longer
  hold, the kernel image build, which lists `TarwinHV`
  (`tessera/build/tarwin-kernel/build-kernel.sh:144`), stops there
  unless `TARWIN_KERNEL_PARTIAL=1` excludes it, and
  `tessera/build/tarwin-kernel/README.md:90` ("`TarwinNet` is the one
  left") is out of date. The file is compiled for every target, not
  only x64, so the three images are affected alike. Not seen here for x64 and rv64:
  `check-profile.sh` was started and gave no verdict (the workspace's
  file system went away under it).
  The repair is the hypervisor owner's: the two sets written from raw
  values (`X64GuestFeatures(rawValue:)`), which allocate nothing.

- Folded at 7069 (AA-061, the change of 6790; read, and the aarch64
  image built here at 7069 with `TARWIN_KERNEL_PARTIAL=1`), §8.1
  rule 2 ("Everything else is compiled for general-purpose registers
  only"). **The gap of 3778 is closed for aarch64 and narrowed for
  x64.**
  - `tessera/build/tarwin-kernel/build-kernel.sh` now forwards
    `-Xcc -mgeneral-regs-only` to every aarch64 module (`:46`) and
    `-Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone` to
    every x64 module (`:60`); rv64 modules stay `rv64imac_zicfilp1p0`
    (`:74`), an ISA string with no floating-point or vector extension.
  - On aarch64 the build then reads the link
    (`:295`, `tarwin-arch-aarch64/tests/check-image-general-registers.sh`):
    an instruction that names a `v`, `q`, `d`, `s`, `h`, `b`, `z`,
    `p`, `za` or `zt` register, FPCR or FPSR fails the build unless
    its function is one of the eleven entry routines of
    `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/floating-point.symbols`,
    and a listed routine that names none fails too.
  - Built here: the gate printed "general-purpose registers only
    outside 11 floating-point routine(s)". Counted independently from
    the disassembly of `tarwin-kernel-aarch64.elf` (431 functions) with
    the gate's own pattern: 325 instructions name such a register, all
    in those eleven routines (`tarwin_aarch64_sve_save` 51,
    `tarwin_aarch64_sve_restore` 50, the two streaming routines 48
    each, `tarwin_vector_common` and
    `tarwin_aarch64_context_switch_common` 36 each,
    `tarwin_aarch64_fp_save`, `tarwin_aarch64_fp_restore` and
    `tarwin_aarch64_eret_frame` 18 each, the two ZA routines one
    each); no compiled Swift function does (15 functions and 70
    instructions at the last count above). The stack-depth check of
    the same build passed ("stack depth 3392 of 32768 bytes").
  - **Gaps that stand.** The x64 link has no such gate: AA-061 says so
    itself ("The x64 image has no equivalent gate yet; the flags alone
    hold it"), and the x64 image was not built here. rv64 has none
    either; its ISA string is what holds it. No function of the
    composition is marked for floating point, so the first sentence of
    rule 2 (a bracket around every use) still has no subject in the
    image, as the entries above record.
  - The image is still partial. The build excluded `TarwinHV`,
    `TarwinHVCalls` and `TarwinNet`
    (`tarwin-kernel-aarch64.excluded`): the gap of 6700 above stands
    (`tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift:26` still
    builds `all` from an array literal), and `TarwinHVCalls` now falls
    with the module it imports, which the 6700 entry did not name.
- Folded at 7069 (AA-060 with KC-027, the change of 6720; read, tests
  not run), §8.4 ("Per-CPU variables are declared through `kcore`'s
  per-CPU storage type, which places them in the per-CPU block").
  The gap above ("kcore has the types and nothing declares a variable
  through them") is **narrowed in the aarch64 package and stands in
  the image.**
  - `ArmPerCPUControl`
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/PerCPUBlock.swift:11`)
    is the seven words the entry assembly reads through the per-CPU
    base, as one variable placed first in an `ArmPerCPUSection`
    (`:53`), which is a `PerCPUSectionLayout` of kcore; the section
    cannot be made if the variable is not at offset 0 with the
    assembly's size. Another package declares its variables with
    `declare(_:)` (`:79`); `initializeBlock(base:control:)` (`:123`)
    writes the control words and zeroes the rest; the running CPU's
    instance is `armPerCPUVariable(_:in:)` (`:152`, through TPIDR_EL1)
    and a named CPU's is `slot(_:forCPU:firstBlock:)` (`:104`).
    `tests/IPIProbe/run.sh` runs two QEMU CPUs on blocks made this way
    (not run here).
  - **Gaps that stand.** No source outside `tarwin-arch-aarch64` and
    kcore names `ArmPerCPUSection`, `ArmPerCPUControl`,
    `PerCPUVariableOffset` or `PerCPUSectionLayout` (searched in every
    package's sources and in `tessera/build/tarwin-kernel`). The
    composition still writes the block as raw words at
    `ArmPerCPUExceptionLayout` offsets
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:150`
    to `:156`), so the linked aarch64 kernel declares no per-CPU
    variable through kcore's type, and no kernel package declares one
    of its own. x64 and rv64 have no counterpart: their blocks are
    still `X64PerCPULayout` and `Rv64PerCPULayout` word tables
    (`ArchX64.swift:161`, `ArchRv64.swift:105`).

- Folded at 7266 (AX-057 and AR-065, the change of 7253; read, tests
  and probes not run), §8.4 ("Per-CPU variables are declared through
  `kcore`'s per-CPU storage type, which places them in the per-CPU
  block"). The last sentence of the entry above ("x64 and rv64 have no
  counterpart") is **superseded in the two packages and stands in the
  images.**
  - x64: `X64PerCPUControl`
    (`tarwin-arch-x64/Sources/TarwinArchX64/PerCPUBlock.swift:10`) is
    the words the entry assembly reads through the GS base, as one
    variable placed first in an `X64PerCPUSection` (`:59`); `declare`
    `:85`, `slot(_:forCPU:firstBlock:)` `:110`, `initializeBlock`
    `:129`, `x64InstallPerCPUBase(_:section:)` `:157`,
    `x64PerCPUVariable(_:in:)` `:173`.
  - rv64: `RvPerCPUControl`
    (`tarwin-arch-rv64/Sources/TarwinArchRv64/PerCPUBlock.swift:10`),
    read through `tp` and, from user mode, `sscratch`, first in an
    `RvPerCPUSection` (`:64`); `declare` `:89`, `slot` `:114`,
    `initializeBlock` `:133`, `rvPerCPUVariable(_:in:)` `:169`.
  - Evidence in each package: four tests of `PerCPUBlockTests.swift`
    (the Swift layout against the assembly source and the word
    layout; one instance per CPU; the same words as the word
    initializer; refused blocks), and `tests/IPIProbe/run.sh`, which
    the registry has as `probe.x64.ipi` and `probe.rv64.ipi`
    (`conformance/Sources/HostSuites/Registry.swift:943`, `:899`).
  - **Gaps that stand.** No source outside the two packages names
    `X64PerCPUSection`, `X64PerCPUControl`, `RvPerCPUSection` or
    `RvPerCPUControl` (searched in every package's sources and in
    `tessera/build/tarwin-kernel`). The compositions still build
    their blocks with the word initializers the decisions keep for
    them: `initializeX64PerCPUControlBlock` and
    `x64InstallPerCPUBase(_:bytes:)`
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:160`,
    `:193`), `initializeRv64PerCPUControlBlock` (`ArchRv64.swift:104`),
    and raw words on aarch64 (`ArchAarch64.swift:150` to `:156`). So
    on the three architectures the type §8.4 requires exists beside
    the entry assembly's words, no linked kernel declares a per-CPU
    variable through it, and no kernel package outside the
    architecture packages declares one of its own.

- §8.3 ("a shadow stack (... aarch64 GCS when present ...) beside it";
  "Interrupts and exceptions run on per-CPU stacks of the same size"),
  the architecture half on aarch64, added at 7897 (decision AA-062).
  `tarwin-arch-aarch64` can now run the kernel on guarded control
  stacks: `ArmKernelShadowStacks.admitted`
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelShadowStack.swift:40`)
  admits them when FEAT_GCS is machine-wide and the root uses the
  guarded (FEAT_S1PIE) layout; `armKernelShadowStackPage`
  (`StageOne.swift:296`) is the leaf an ordinary store cannot write,
  mapped by `ArmKernelTranslation.insertShadowStack` and
  `protectShadowStack` (`UserTranslation.swift:679`, `:692`); the
  checked initializer (`KernelShadowStack.swift:62`) proves a thread's
  and a CPU's exception extent against the root, each with a guard
  page below; `enter` (`:135`, `tarwin_aarch64_gcs_enter`,
  `Sources/TarwinArchAarch64Asm/Entry.S:3076`) turns return checking
  on for the CPU; the exception entry moves to the per-CPU exception
  shadow stack at the first level and returns to the interrupted one,
  and thread work runs on the thread's. Tests:
  `tests/TarwinArchAarch64Tests/KernelShadowStackTests.swift` and
  `tests/KernelShadowStackProbe/run.sh`, which passed here on a QEMU
  11.1.3 `max` CPU (store to the page faults before and after the
  enable; a forged return is taken without GCS and raises the GCS
  exception with it; two threads switch on their own shadow stacks; an
  exception and one nested in it run on the exception shadow stack)
  and reports NOT RUN on an emulator whose CPU has no FEAT_GCS (the
  PATH's 6.2.0 here), failing instead when `TARWIN_REQUIRE_GCS=1`.
  So `armWriteGCSControl` "has no caller" in the entry above is no
  longer the whole state on aarch64: the package has the path.
  **The gap that stands** is in the linked kernel, outside this
  package: `tessera/build/tarwin-kernel` builds its aarch64 root with
  `layout: .direct` and no optional feature
  (`Sources/TarwinKernel/ArchAarch64.swift:78`), under which no
  shadow-stack leaf exists, maps the placed stacks' shadow storage as
  plain data and never calls `enter`; its per-CPU block leaves the
  gate word zero (`ArchAarch64.swift:152`), so the entry path behaves
  as before. The probe is not in the conformance registry, and the
  registry's emulator was not checked for FEAT_GCS here.

### §9 Objects, handles and rights — Mechanism

- §9.2: kind codes `tarwin-object/Sources/TarwinObject/ObjectKind.swift:24`.
- §9.3: handle value layout `tarwin-object/Sources/TarwinObject/Handle.swift:36`,
  table limit `Handle.swift:2`.
- §9.4: `Resource.swift:4`. §9.5: `Entitlements.swift`,
  `tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift`.
- §9.6: observers in arming order `SignalObservers.swift:77`.
- §31 row "Grants and presence": `ObjectHeader.swift:52` strips `Transfer`
  and `Duplicate` from `Presence`.
- Re-read clause by clause at 2481 (files are in
  `tarwin-object/Sources/TarwinObject/`).
  §9.1: the header is `ObjectHeader` (`ObjectHeader.swift:29` to `:39`:
  koid, owning job, kind, maximum rights, references, handle references,
  signal bits); koids come from `KoidSource` (`:4`), a counter that is
  never reused. In-flight operations and their `Cancelled` completion:
  `OperationCancellation.swift:9`. Outside tests and tools, headers are
  constructed by the hosted kernel
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:117`,
  `MemoryObjects.swift:106`) and for services
  (`tarwin-ipc/Sources/TarwinIPCChannels/ServiceBindings.swift:128`); the
  linked kernel image creates no object.
  §9.2: all codes 19 to 32 are constants in `ObjectKind.swift`. **Gap:**
  no source outside that file (tests aside) names `TarwinKind.stream`
  (14), `.wakeLock` (15), `.ring` (29), `.workInterval` (30) or
  `.performanceSession` (31), and none passes those codes as a literal
  `kind:`; so no source creates a header of those five types or checks a
  handle for them (the ring, work-interval and counter mechanisms exist
  without being objects a handle can name).
  §9.3 rule 1: `Handle.swift:39` is the stated expression; 0 is refused at
  `:60`. Rule 3: `Handle.swift:2`, `:3`, and the job ceiling
  `JobTree.swift:42`, `:80`. Rule 4: lookups under a read epoch and a
  writer lock for changes, `HandleTable.swift:161` to `:164`. **Gap, rule
  1 "`salt` (8 bits) is chosen randomly when the process is created":**
  `HandleTable.init(storage:salt:)` (`HandleTable.swift:186`) takes the
  salt from its caller, and the one kernel that creates processes passes
  the process counter
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:244`,
  `LaunchExecution.swift:38`, `:231`: `UInt8(truncatingIfNeeded:
  nextProcess)`), which is predictable.
  §9.4: the ten kinds `Resource.swift:3`; `ResourceDirectory` (`:37`)
  registers resource objects until sealed and answers `authorizes`
  (`:95`). **Gap:** three kinds are checked through it, `network`
  (`tarwin-net/Sources/TarwinNet/ApplicationPolicy.swift:10`), `probe`
  (`tarwin-probe/Sources/TarwinProbe/ObjectAuthority.swift:44`) and
  `debug` (`tarwin-trace/Sources/TarwinTrace/ObjectAuthority.swift:22`);
  no source constructs a `ResourceDirectory` outside tests, so no
  resource is "created by the kernel at boot and given to `tessera.init`",
  and no call checks `Launch`, `DeviceRoot`, `Namespace`, `Power`,
  `Clock`, `Security` or `Hypervisor` through it.
  §9.5: see §25 (the entitlement functions are not called outside tests).
  §9.6: `SignalObserverSet` (`SignalObservers.swift:85`), one-shot and
  repeating modes (`:4`).
- Re-read clause by clause at 3607, caller by caller (searches outside
  tests, benchmarks and `conformance/`; files without a folder are in
  `tarwin-object/Sources/TarwinObject/`). Since 2481 the kernel call
  context exists (`tarwin-syscall/providers/Sources/TarwinCallKernel`,
  with `tarwin-ipc/kernel`, `tarwin-device/kernel` and
  `tarwin-gpu/gpu-kernel` over it), and it is a second maker of
  objects beside the hosted kernel. The linked kernel
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel`) still names none
  of `ObjectHeader`, `HandleTable`, `KoidSource` or `ResourceDirectory`.
  - §9.1. Headers are now also constructed by the kernel call context:
    events and event pairs (`TarwinCallKernel/ObjectSpace.swift:232`,
    `:241`), the root job, jobs and processes (`TaskSpace.swift:146`,
    `:336`, `:493`), threads (`ThreadSpace.swift:130`), channels and
    ports (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelChannelSpace.swift:309`,
    `KernelPortSpace.swift:224`), device slots and register ranges
    (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:310`,
    `:329`) and fences (`tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift:343`).
    **Gap ("a kernel object identifier ... unique for the boot"):** a
    `KoidSource` is constructed by the hosted kernel only
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:27`);
    the spaces above take theirs from whoever composes them, and nothing
    does outside tests. **Gap ("its signal state and observers"):** the
    header holds the signal word (`ObjectHeader.swift:39`) and no
    observers; see §9.6. **Gap ("destruction cancels in-flight
    operations, which complete with `Cancelled`"):**
    `ObjectOperationCancellationSet` (`OperationCancellation.swift:83`)
    is named by no source but its own file. The kernel call context
    passes the event on instead (`CallMachine.invalidated(process:name:)`,
    `TarwinCallKernel/CallMachine.swift:68`), and `CallMachine` has no
    conformer outside tests and the LibTessera target probe; the hosted
    kernel cancels network operations only
    (`tarwin-net/Sources/TarwinNet/NetWorker.swift:880`, `:986`).
  - §9.2, since EX-156: `TarwinKind.stream` is now created and checked by
    `tarwin-syscall/streams` (`KernelStreamSpace.create`,
    `KernelStreamContext.hold`); the statement below stands for the
    other four types.
  - §9.2. Repeated per type: `TarwinKind.stream` (14), `.wakeLock`
    (15), `.ring` (29), `.workInterval` (30) and `.performanceSession`
    (31) are still named by no source but `ObjectKind.swift`, and no
    source passes those codes as a literal `kind:`. The other types
    each have a source that names them: 1 to 13 and 16 in the call
    providers, `tarwin-ipc`, `tarwin-net`, `trfs` and the hosted
    kernel; 19 to 23 in `tarwin-device`; 24 and 25 in
    `tarwin-hv/Sources/TarwinHVCalls`; 26 in `tarwin-probe`; 27 in
    `Resource.swift`, `KernelDeviceContext.swift` and
    `ProcessCreation.swift`; 28 in `tarwin-ipc/Sources/TarwinIPCChannels`;
    32 in `tarwin-gpu`. A `VirtualMachine`, `VirtualCpu`, `Probe`,
    `Interrupt`, `DmaBuffer`, `IommuDomain` or `Resource` header is
    constructed by no source outside tests, the conformance programs
    and a driver test tool (`drivers/virtio/Tools/BlockQTest`): those
    types are checked on handles, and nothing makes the object.
  - §9.3 rule 1. The expression is `Handle.swift:39` and
    `HandleTable.swift:299`. The salt gap stands for the hosted kernel
    (`Kernel.swift:244`, `LaunchExecution.swift:38`, `:231`, the process
    counter). The kernel call context takes it with the image the
    machine prepares (`ProcessImage.salt`,
    `TarwinCallKernel/ProcessCreation.swift:21`, "drawn from the
    kernel's entropy source"; passed on at `:200`), so the rule holds
    there when a machine supplies a random byte; no machine exists
    outside tests. Not in the specification and not in
    [decisions](decisions.md): an entry whose 36-bit generation is used
    up is retired and never named again (`HandleTable.swift:404`,
    `:482`; `Handle.swift:38`), which keeps "never reused" names at the
    cost of the slot.
  - §9.3 rule 2. In the kernel call context a handle is resolved by
    `pinWithinEpoch(name, kind:need:)` with the type and the rights the
    call needs, and the three errors are told apart (for example
    `TarwinCallKernel/CallContext.swift:369` to `:374`,
    `ProcessCreation.swift:89` to `:93`). Not checked call by call
    here; section 10's entry lists the calls without a provider.
  - §9.3 rule 3. `JobPolicy.handlesPerProcess` and its default
    (`JobTree.swift:6`, `:79`), refused above 1,048,576 at `:42` and at
    `Job.setPolicy` (`tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:68`).
    The table's storage comes with the prepared image
    (`ProcessStorage`), so its size is the machine's.
  - §9.3 rule 4. As recorded.
  - §9.4. Two more kinds are checked through `ResourceDirectory`:
    `Launch` at `Process.create`
    (`TarwinCallKernel/ProcessCreation.swift:96`, `proveLaunch`) and
    `DeviceRoot` at the device-slot calls
    (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:208`);
    `Power` has an authority type
    (`tarwin-power/Sources/TarwinPowerPolicy/Authority.swift:11`). That
    makes six of ten: `Namespace`, `Clock`, `Security` and `Hypervisor`
    are checked by nothing. **Gap ("Resources are created by the kernel
    at boot and given to `tessera.init`"):** unchanged, and now with a
    second half. `ResourceDirectory(slots:)` is called by no source
    outside tests, `KernelTaskSpace.bind(resources:)`
    (`TaskSpace.swift:203`) has no caller, so in every composition
    `Process.create` answers `AccessDenied` (`ProcessCreation.swift:82`:
    "any resource before the registry is bound"). The protected copy of
    the same registry (`ProtectedResourceDirectory`,
    `tarwin-security/Sources/TarwinSecurity/ProtectedRecordTables.swift:391`;
    `createResource`, `sealResources`,
    `tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift:284`,
    `:292`) records kind, object and rights in gated pages; nothing
    calls it outside tests, and no source consults both, so which of
    the two registries answers a check is not composed.
  - §9.5. The entry above ("not called outside tests") is out of date.
    The intersection is `ProcessExecution.effectiveEntitlements`
    (`ProcessExecution.swift:264`), and it is asked at thread creation
    for `tessera.scheduling.realtime`
    (`TarwinCallKernel/ThreadSpace.swift:322`), at endpoint creation
    for the network entitlements
    (`tarwin-net/Sources/TarwinNet/EndpointCalls.swift:13`,
    `NetWorker.swift:1288`), at the driver memory calls
    (`tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift:17`,
    `:299`, `:1032`) and for Ember
    (`tarwin-gpu/Sources/TarwinGPU/Context.swift:54`). **Gap:**
    `TarwinEntitlement.tirDynamic` and `.hypervisor` are named by no
    source but `Entitlements.swift`: nothing checks "dynamic code
    (`tessera.tir.dynamic`)" or "virtualization (`tessera.hypervisor`)"
    at a call (`virtualMachineCreationPermitted`,
    `tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift:21`,
    has no caller). `Process.create` narrows the executable's
    entitlements by a word of the request
    (`ProcessCreation.swift:202`), which the section does not mention
    and which can only remove. See §25 for where the executable's set
    comes from.
  - §9.6. Two observer sets exist. The one this entry cited,
    `SignalObserverSet` (`SignalObservers.swift:85`), is constructed
    only by the coverage tool
    (`tarwin-object/Sources/TarwinObjectCoverage/Coverage.swift:105`).
    The one in use is `SignalObservers`
    (`tarwin-ipc/Sources/TarwinIPCObservers/SignalObservers.swift:42`,
    "One FIFO beside each observable header", one-shot and repeating,
    delivered in arming order), held in a `SignalRegistry` that the
    hosted kernel alone constructs
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:108`);
    so "Observers are kept in the object" is met by a table keyed by
    the object, an unrecorded choice. `Object.wait`: the provider is
    `ObjectWaitCalls`
    (`tarwin-syscall/providers/Sources/TarwinKernelCalls/ObjectWaitCalls.swift:37`),
    with contexts in the hosted kernel
    (`TarwindKernel/Calls.swift:261`) and in the kernel call context
    (`TarwinCallKernel/CallContext.swift:355`), where sleepers wait on
    an address queue keyed by the object and are woken on a signal
    change (`wakeObjectWaiters`). **Gap, `Object.waitAsync` in the
    kernel call context:** two providers answer call 80,
    `WaitAsyncCalls` (`tarwin-ipc/Sources/TarwinIPCObservers/WaitAsyncCalls.swift:16`,
    context `SignalCaller`, implemented by the hosted kernel,
    `TarwindKernel/TimerIntegration.swift:73`) and
    `ObjectWaitAsyncCalls`
    (`tarwin-syscall/providers/Sources/TarwinObjectCalls/ObjectWaitAsyncCalls.swift:36`,
    context `ObjectWaitAsyncContext`), and the second has no conformer
    at all. In the kernel call context a signal change ends at
    `CallMachine.signalsChanged` (`CallMachine.swift:73`: "deliver its
    asynchronous observers in arming order"), which nothing implements
    outside tests.
  - Status stays Mechanism.
- Folded at 4111 (IP-072, the change of 4047; read, tests not run),
  §9.6: the gap "`Object.waitAsync` in the kernel call context" above is
  narrowed. `KernelObserverSpace`
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelObserverSpace.swift:87`)
  pools one list of eight observers per observed object, found from the
  koid, and `KernelObserverContext` conforms to `SignalCaller`
  (`KernelObserverContext.swift:104`), so `WaitAsyncCalls` composes over
  the kernel call context; `settle` delivers in arming order to the
  ports the observers name
  (`kernel/Tests/TarwinIPCKernelTests/ObserverSpaceTests.swift`, with
  `ObserverSpaceBenchmarkTests.swift`). **Gaps that stand:** nothing
  outside `tarwin-ipc` and its tests constructs the space or the
  context; a signal change still reaches the space only through
  `CallMachine.signalsChanged`, and `CallMachine` has no conformer
  outside tests and probes (section 12, the re-read of 3778); the
  package's README lists as not done signal waits submitted through a
  port's ring, cancellation when the name an observer was armed through
  is closed, and timer objects; the second provider of call 80,
  `ObjectWaitAsyncCalls`, still has no conformer of its context.

- Folded at 5363 (IP-075, the change of 5319; read, tests not run),
  §9.1 (a close cancels the asynchronous operations started through
  the name): the native kernel's port space now does it for every
  operation that reserves a completion slot. `KernelPortSpace` takes
  optional `portOwners` storage, one `PortOwnerEntry` per completion
  slot (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelPortSpace.swift:42`,
  `:159`), chains each slot under the (process, name) it was reserved
  through from a journal `CompletionPort.takeNewOwner` hands out
  (`tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:363`), and
  `invalidated(process:name:)` (`KernelPortSpace.swift:471`) queues
  the name's entries for `settle`, which cancels what is still pending
  through `CompletionPort.cancel(owner:)` (`:374`) and the machine's
  `cancelOperation`. Tests `NameCloseTests` (eight: observers, timers,
  duplicates, another process, a closed port) and
  `NameCloseBenchmarkTests`. This closes, for the package, the item
  the IP-072 and IP-074 entries of sections 9 and 16 list as not
  covered ("cancellation when the name an observer was armed through
  is closed"). **Gaps that stand:** a space made without `portOwners`
  cancels nothing (`:101`), and nothing outside the tests makes one
  with it; the call arrives through `CallMachine.invalidated`
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift:165`),
  whose only conformer outside tests is the conformance guest's, an
  empty function (`conformance/guest/Sources/GuestCases/Syscalls.swift:242`);
  `TarwinIPCKernel` is not in the linked kernel's module list.

### §10 System calls — Mechanism

- §10.1: `tarwin-loader/Sources/TarwinLoader/PlainImageBindingInstallation.swift:295`.
- §10.2: per-architecture traps
  `tarwin-syscall/Sources/TarwinSyscall/{Arm64Trap,X64Trap,Rv64Trap}.swift`;
  status word `Entry.swift:28`; sorted call index
  `tarwin-syscall/Sources/CallIndex/Catalogue.swift:67`.
- §10.3: `tarwin-syscall/Sources/TarwinSyscall/UserCopy.swift`; over the
  architecture's unprivileged routines,
  `tarwin-syscall/arch-copy/Sources/TarwinUserCopy/`.
- §10.4: time page `tarwin-time/Sources/TarwinTime/TimePage.swift:21`.
- §10.5: ring bounds `tarwin-ipc/Sources/TarwinIPC/Ring.swift:21`; polling
  turn `tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift:110`, the
  dedicated CPU's pass and Power-policy admission
  `tarwin-ipc/Sources/TarwinIPCObservers/RingPolling.swift:71`, which ports
  a CPU polls `tarwin-ipc/Sources/TarwinIPC/RingPollDirectory.swift:108`.
  At 2486 (IP-055) a submission record can carry any asynchronous system
  call, not only the core object set: opcode namespace one holds the
  train's call number (`tarwin-ipc/Sources/TarwinIPC/PortSubmissions.swift:74`,
  `:267`) and the ring's work hands it to
  `PortRingAsyncCallBackend.submitCall`
  (`tarwin-ipc/Sources/TarwinIPCObservers/RingExecution.swift:76`).
  In the native kernel a ring-backed port is created by
  `KernelPortContext.createRingPort` and entered through the context's
  `PortEnterCaller` conformance
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelPortContext.swift`,
  IP-060); the range is pinned through `PortCallMachine.pinPortRing` for
  the port's whole life and returned by `KernelPortSpace.settle`
  (`tarwin-ipc/kernel/Tests/TarwinIPCKernelTests/PortRingTests.swift`,
  `PortRingBenchmarkTests.swift`).
  **Gap (§10.5 rule 1, "in a Memory object shared between the process and
  the kernel"):** no kernel composition conforms to `PortCallMachine` yet,
  so `pinPortRing` has no implementation over `tarwin-mm`'s Memory objects
  outside the test host, and the dedicated polling CPU's pass
  (`RingPolling.swift`) is not driven from the native port space.
  **Gap (§10.5 rule 2, "LibTessera writes operations (I/O, timers, waits,
  channel operations) to the submission ring"):** nothing conforms to
  `PortRingAsyncCallBackend` or `PortRingBackend` outside
  `tarwin-ipc/tests/TarwinIPCTests/RingExecutionTests.swift`, so no I/O
  call of another package is submitted through a ring yet.
  Narrower at 5905 (IP-076) for channel operations: see section 16's
  entry at 5955.
  The writing half exists: `libtessera/Sources/LibTesseraNative/Submissions.swift`
  (`SubmissionRing`, LT-019, LT-020) writes waits, timers, channel
  operations and asynchronous calls, and
  `libtessera/Tests/LibTesseraNativeTests/SubmissionRingTests.swift` has
  `PortSubmissions` and `CorePortRingWork` take them from the same memory.
- On a target: `tarwin-syscall/tests/UserTrapProbe/run.sh` enters an
  unprivileged process under QEMU on aarch64, x64 and rv64; its system
  calls reach the trap decoders, `dispatchCall`, `UserCopy` and five
  providers composed with `CallProviderRouter` inside `UserCopyProvider`
  (`HandleCalls`, `EventCalls`, `ObjectWaitCalls`, `WaitCalls`,
  `NamespaceCalls`), compiled against a concrete context with allocation
  forbidden. Since EX-134 the context of the first four is the package's
  own `KernelCallContext` over a `KernelObjectSpace`
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/`); only the machine
  under it (`ProbeMachine`) and the namespace boundary are the probe's. It checks the result registers and preservation of every
  other register (§10.2), the argument block of a nine-argument call
  (§10.2 rule 2), InvalidArgument for a faulting buffer or block (§10.3),
  termination for a call outside LibTessera's code (§10.1), signals and
  level-triggered Object.wait on an Event and an EventPair (§9.6), and
  the non-sleeping outcomes of Sync.wait32 and Sync.wake (§15.2).
- Gap: that probe's entry code is its own. The linked kernel installs each
  architecture package's trap vectors
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Arch{Aarch64,X64,Rv64}.swift`
  `archInstallTraps`, IM-015), but its exception dispatch classifies and
  halts: no system call is dispatched from it and there is no user process
  to make one. The probe has one thread and no timer, so no call made from
  a user process has slept and been woken, and only the calls of those
  five providers have been made from one.
- Gap, read at 2430: a call provider under
  `tarwin-syscall/providers/Sources/` decodes and validates the wire shape
  and hands the operation to a context protocol. No source under
  `tessera-packages/tarwin/` outside tests conforms to any of them except
  `PowerCallContext` (`tarwin-power/Sources/TarwinPowerCalls/PowerCallBridge.swift`).
  (Corrected at 2449: `tarwin-syscall/channel-calls` takes
  `HandleRetirement` as a generic constraint and does not conform to it;
  its conformers are the hosted kernel's `Retirement` and probes.) Eighteen have
  conformers only in the hosted kernel
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/`, TarwinHosted.md):
  `ChannelCreateContext`, `CurrentThreadContext`, `EventNamespace`,
  `ExitingProcessContext`, `HandleCallContext`, `JobControlContext`,
  `ObjectPropertyContext`, `ObjectWaitContext`, `PinnedWaitWord`,
  `ProcessControlContext`, `ProcessLaunchContext`, `ThreadControlContext`,
  `ThreadExitContext`, `ThreadManagementContext`, `ThreadObjectContext`,
  `ThreadSpawnContext`, `TimeCallClock`, `WaitQueueContext`. Nineteen
  have none outside tests, in the hosted kernel or anywhere:
  `ChannelCallContext`, `CrashReporterContext`, `CurrentProcessContext`,
  `DebugCallContext`, `EndpointIoContext`, `FileIoContext`,
  `LogCallContext`, `MemoryObjectContext`, `NamespaceContext`,
  `ObjectWaitAsyncContext`, `ObjectWaitParkContext`, `PresenceContext`,
  `RandomCallContext`, `StreamContext`, `SystemInfoContext`,
  `ThreadCreationContext`, `TimeDetailsSource`, `TraceCallContext`,
  `WaitCallContext`. (Found by searching every Swift source of
  `tessera-packages/tarwin` and `tessera-packages/tessera/build` for each
  protocol name; the subsystem packages have call layers of their own, such
  as `tarwin-mm/Sources/TarwinMM/MemoryCalls.swift` and
  `tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift`, which were not
  matched to these protocols.) So for the native kernel the calls of these
  providers end at a protocol with nothing behind it; section 1.4 rule 3
  does not count that as an implementation of the call.
  (Checked at 3010 by building it: the hosted kernel no longer compiles, so
  those eighteen conformers are source that does not build. `swift build
  --target TarwindKernel` in `tessera/build/tarwin-hosted` stops at
  `Sources/TarwindSigning/Admission.swift:95`, where `verifyHybridSignature`
  is ambiguous between `TarwinLoader` and `TarwinW0Verify`; with that call
  qualified it stops at six conformances that have fallen behind their
  protocols: `Retirement` lacks `HandleRetirement.lastHandleClosed(koid:kind:)`
  (`Calls.swift:18`), `CallContext` lacks `WaitQueueContext.liveOwner32`
  (`Calls.swift:25`, which still has the earlier `owner(of:ifEqualTo:)`),
  its `launch` takes `initialHandles` where `ProcessLaunchContext` passes
  the copied `initialEntries` (`LaunchExecution.swift:113`), it lacks
  `EndpointCallContext.copyOutSlice` (`EndpointRegistration.swift:9`),
  `HostedMemoryCallContext` has the array forms of `MemoryCallContext`'s
  `copyIn(address:into:)` and `copyOut(address:from:)`
  (`MemoryObjects.swift:132`), and `HostedSchedulerMachine` lacks the
  floating-point and CPU-accounting hooks of `SchedulerMachine`
  (`Scheduling.swift:154`). No test of `TarwindKernelTests` can run until
  it builds.)
- Narrowed by EX-134: `KernelCallContext`
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift`)
  is a package source that conforms to `HandleCallContext`,
  `EventNamespace`, `WaitCallContext`, `WaitQueueContext`,
  `ObjectWaitContext` and `ObjectWaitParkContext`, and `KernelRetirement`
  to `HandleRetirement`. It is held to the kernel profile on the three
  ISAs (`tarwin-syscall/tests/check-kernel-profile.sh`), its sleeping,
  waking, cancelling and timing-out paths run on host threads
  (`providers/Tests/TarwinCallKernelTests`), and the user-trap probe runs
  its non-sleeping paths on the three targets. Since EX-135 it also conforms to `ObjectPropertyContext` and `ThreadObjectContext`, with the info record of each type asked of `CallMachine.objectInfo`; the `Job`, `Process` and `Thread` records are produced by `KernelTaskSpace.objectInfo` (EX-163). Still a **Gap:** nothing in
  `tessera/build/tarwin-kernel` conforms to `CallMachine` or composes the
  context, so the linked kernel dispatches none of these calls; and the
  other protocols listed above are as they were.
  Recounted at 2531 by matching each protocol name in the inheritance
  clause of every type and extension declaration outside tests (generic
  constraints left out): of the thirty-seven, eight are met by
  `KernelCallContext` (`EventNamespace`, `HandleCallContext`,
  `ObjectPropertyContext`, `ThreadObjectContext`, `WaitCallContext` and
  `ObjectWaitParkContext`, and through those two `WaitQueueContext` and
  `ObjectWaitContext`), twelve only by the hosted kernel, and seventeen by
  nothing: `ChannelCallContext`, `CrashReporterContext`,
  `CurrentProcessContext`, `DebugCallContext`, `EndpointIoContext`,
  `FileIoContext`, `LogCallContext`, `MemoryObjectContext`,
  `NamespaceContext`, `ObjectWaitAsyncContext`, `PresenceContext`,
  `RandomCallContext`, `StreamContext`, `SystemInfoContext`,
  `ThreadCreationContext`, `TimeDetailsSource`, `TraceCallContext`.
  Since EX-136 `KernelTaskContext` (`TarwinCallKernel/TaskContext.swift`)
  also meets `CurrentProcessContext`, `CurrentThreadContext`,
  `ExitingProcessContext`, `JobControlContext`, `ProcessControlContext` and
  `ThreadExitContext`, so `CurrentProcessContext` leaves the last list and
  the other five are no longer met only by the hosted kernel.
- Re-read clause by clause at 2550. Present and unchanged: §10.2 the three
  register conventions (`Arm64Trap.swift`, `X64Trap.swift`,
  `Rv64Trap.swift`), rule 1 `syscallStatus` (`Entry.swift:26`), rule 2 the
  argument block (`Dispatch.swift:138`, `syscallTailBytes`
  `Entry.swift:13`), rule 4: `call-index` sorts the names of
  16-libtessera.md section 23 and writes one generated file to both sides
  (`tarwin-syscall/Sources/CallIndex/Driver.swift:26`); the kernel's
  `CallNumbers.swift` and
  `libtessera/app/Backend/Tarwin/CallNumbers.swift` are byte for byte the
  same at 2550 (compared here, 174 numbers). The tool is run by hand
  (`swift run call-index`, `--check` in the host suites,
  `conformance/Sources/HostSuites/Registry.swift:268`), not by a build.
  §10.4 time page: sequence word, clock parameters and UTC words
  (`tarwin-time/Sources/TarwinTime/TimePage.swift:5`), at the first page
  of the top 2^36 bytes of the user range (`:83`, Appendix A.2). §10.5
  rule 1 and rule 4: 64-byte records and 64 to 65,536 entries
  (`tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift:58`, `:209`),
  completions held in the port's slab while the ring is full
  (`tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:74`, state `held`).
- **Gap, §10.1 ("The loader records the address range of LibTessera's code
  in each process"):** the loader computes the range
  (`tarwin-loader/Sources/TarwinLoader/SystemCallRange.swift:22`) and stores
  it in `ImageLoadRegistration.systemCallRange`
  (`ImageLoadRegistration.swift:13`), which no source reads. The launch
  contract has a field for it
  (`tarwin-task/Sources/TarwinTaskCore/LaunchContract.swift:42`,
  `SyscallRange`, `:123`), and no source outside the tests constructs a
  `SyscallRange` or a launch contract. The dispatcher takes the range as an
  argument (`libraryCode`, `Dispatch.swift:117`); the callers that pass one
  are the user-trap probe, the W1 bootstrap and the hosted kernel, each
  with a range of its own making. So no path carries the loader's range to
  the trap entry.
- **Gap, §10.1 ("terminates the process with `TARWIN-S0001`"):** the
  dispatcher answers `terminateBadOrigin` and
  `tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift:111` turns that answer into the
  log entry, but nothing calls that function, and the only code that acts
  on the answer is the probe, the W1 bootstrap (stops,
  `tessera/build/tarwin/Sources/TarwinW1Bootstrap/TrapDispatch.swift:67`)
  and the hosted kernel
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:672`).
- **Gap, §10.3 ("only through copy routines that use unprivileged loads and
  stores"):** the routines are joined to the system-call layer but no kernel
  composition uses the join. `ArchUserCopy`
  (`tarwin-syscall/arch-copy/Sources/TarwinUserCopy/Aarch64.swift`,
  `X64.swift`, `Rv64.swift`; decision EX-148) conforms to
  `UserCopyPrimitive` over each architecture package's fault-recoverable
  copies (`armCopyFromUser` over `ldtr`/`sttr`, `x64CopyFromUser` over
  `stac`/`clac`, `rvCopyFromUser` over `sstatus.SUM`), and
  `ArchUserCopyFaults` answers where a fault inside one resumes. The
  user-trap probe (`tarwin-syscall/tests/UserTrapProbe`) serves its system
  calls through them on QEMU for the three architectures, faulting copies
  included. `tessera/build/tarwin-kernel/build-kernel.sh` does not compile
  `TarwinUserCopy` or `TarwinCallKernel`, and no `CallMachine` conformer
  exists outside tests and probes. The other call layers reach user memory
  through boundary protocols of their own (`PortWaitUserOutput`,
  `ChannelUserInput`, `ChannelUserOutput`, `PowerCallUserMemory`) with no
  conformer over the routines. The tag check of the same sentence is the
  §13.11 gap.
- **Gap, §10.2 rule 4 ("generated ... by the build"):** see above; a stale
  table fails a host suite, not a build.
- **Gap, §10.4 ("mapped into every process"):** `PublishedClocks`
  (`tarwin-time/Sources/TarwinTime/PublishedClocks.swift:12`) is
  constructed only by the W1 bootstrap
  (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`,
  which also maps it, `:31`) and the hosted kernel; no source of
  `tarwin-task`, `tarwin-mm` or `tarwin-loader` maps the page when a
  process is made.
- §10.5 and Appendix A.4: a port's ring pair carries any number of
  submissions and completions; its indices wrap (IP-059, TW-033;
  `tarwin-ipc/tests/TarwinIPCTests/RingIndexWrapTests.swift` runs the
  endpoint, the submission reader and the completion port across 2^32).
- Re-read clause by clause, caller by caller, at 4254. Where an entry
  above says otherwise, this one is the later reading.
  - **The linked kernel.** `build-kernel.sh` compiles `TarwinSyscall`,
    `TarwinObjectCalls`, `TarwinSyncCalls`, `TarwinKernelCalls`,
    `TarwinChannelCalls` and `TarwinRandomCalls`, and still not
    `TarwinCallKernel`, `TarwinUserCopy`, `TarwinIPCKernel`, `TRFSKernel`
    or `TarwinMMCalls`. Its exception dispatch no longer halts on a
    system call: the `.systemCall` disposition is a kernel-fault panic on
    the three architectures
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:244`,
    `ArchX64.swift:247`, `ArchRv64.swift:160`), which is right for a
    kernel with no user thread and means no call is dispatched there.
    The trap decoders (`dispatchArm64EL0`, `dispatchX64Syscall`,
    `dispatchRv64EL0`) are called by tests, fuzzers, the two target
    probes, the W1 bootstrap and the hosted kernel, and by nothing else.
  - **The machine boundary.** `CallMachine`
    (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallMachine.swift`)
    now has seven refinements: `ThreadControlMachine`,
    `ProcessLaunchMachine`, `PortCallMachine`, `ServiceCallMachine`,
    `DeviceCallMachine`, `FenceCallMachine` and `FileCallMachine`. Every
    conformer of the eight is a test host or a probe
    (`tarwin-syscall/tests/UserTrapProbe/Kernel.swift:130`,
    `libtessera/Tests/TargetProbe/Kernel.swift:148` and `:277`, and the
    `Host.Machine` of each `*KernelTests` target). **Gap:** the same as
    at 2550, wider: every kernel-profile context of sections 9, 11, 16,
    19, 20 and 22 stands on a machine nothing provides.
  - **The provider contexts, recounted** by matching each protocol name
    in the inheritance clause of every type and extension declaration
    outside tests, probes, fuzzers and the conformance suite. The
    providers under `tarwin-syscall/providers/Sources/` now declare
    thirty-eight context protocols besides `PowerCallContext` and
    `HandleRetirement` (the thirty-seven of 2531 and
    `ProcessCreationContext`). Twenty-one are met by a package source:
    eight by `KernelCallContext` as at 2531; ten by `KernelTaskContext`
    (`CurrentProcessContext`, `CurrentThreadContext`,
    `ExitingProcessContext`, `JobControlContext`,
    `ProcessControlContext`, `ThreadExitContext`, and now
    `ProcessCreationContext`, `ThreadControlContext`,
    `ThreadCreationContext` and `ThreadManagementContext`:
    `TarwinCallKernel/ProcessCreation.swift:69`, `ThreadControl.swift:4`,
    `ThreadSpace.swift`); `ChannelCreateContext` by
    `KernelChannelContext` and `KernelServiceContext`
    (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/`); `FileIoContext` and
    `NamespaceContext` by `KernelFileContext`
    (`trfs/kernel/Sources/TRFSKernel/KernelFileIoCalls.swift:20`,
    `KernelNamespaceCalls.swift:29`). Four are met only by the hosted
    kernel, which did not build at 3010: `PinnedWaitWord`,
    `ProcessLaunchContext`, `ThreadSpawnContext`, `TimeCallClock`.
    (`StreamContext` is met since EX-156 by `KernelStreamContext`,
    `tarwin-syscall/streams`; the kernel composition does not link it.)
    Thirteen are met by nothing: `ChannelCallContext`,
    `CrashReporterContext`, `DebugCallContext`, `EndpointIoContext`,
    `LogCallContext`, `MemoryObjectContext`, `ObjectWaitAsyncContext`,
    `PresenceContext`, `RandomCallContext`, `StreamContext`,
    `SystemInfoContext`, `TimeDetailsSource`, `TraceCallContext`.
  - **Two providers for one call number.** The call layers of the
    subsystem packages, not matched to these protocols at 2430, were
    matched here by the `TarwinCall` names each `CallProvider` decodes.
    Five of the thirteen protocols above belong to a provider whose
    calls a subsystem package decodes a second time, with a context of
    its own: `Random.fill`
    (`tarwin-syscall/providers/Sources/TarwinKernelCalls/RandomCalls.swift`
    and `tarwin-security/random/Sources/TarwinRandomCalls/RandomCalls.swift`),
    `Memory.create`, `resize`, `slice`, `read` and `write`
    (`TarwinKernelCalls/MemoryObjectCalls.swift` and
    `tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift`, which
    decodes all fifteen Memory calls), the fourteen `Endpoint` calls
    (`TarwinKernelCalls/EndpointIoCalls.swift` and
    `tarwin-net/Sources/TarwinNet/EndpointCalls.swift`), `Channel.call`
    (`TarwinKernelCalls/ChannelCallCalls.swift` and
    `tarwin-ipc/Sources/TarwinIPCObservers/BlockingChannelCalls.swift`,
    `AsyncChannelCalls.swift`) and `Object.waitAsync`
    (`tarwin-syscall/providers/Sources/TarwinObjectCalls/ObjectWaitAsyncCalls.swift`
    and `tarwin-ipc/Sources/TarwinIPCObservers/WaitAsyncCalls.swift`).
    The argument counts of each pair agree except for one.
    **Gap (§10.2 rule 4, one table "generated into both LibTessera and
    the kernel"; §31):** the two providers of `Random.fill` take
    different words under the one number. `TarwinRandomCalls` takes one,
    the address of a 32-byte seed (`RandomCalls.swift:19`), which is what
    LibTessera issues (`libtessera/Sources/LibTesseraNative/Random.swift`,
    `libtessera/Tests/LibTesseraNativeTests/FastPathTests.swift:168`);
    `TarwinKernelCalls` takes two, a buffer and a length
    (`RandomCalls.swift:16`), and would refuse LibTessera's call or read
    a length from an unset register. Both modules are compiled into the
    linked kernel; no source composes either, so nothing yet decides
    which answers. `Probe.attach` has a number (`probeAttach`, private
    bank) and decoding functions (`tarwin-probe/Sources/TarwinProbe/Native.swift:14`)
    but no `CallProvider`, as section 27 records.
  - §10.1, unchanged: `ImageLoadRegistration.systemCallRange`
    (`tarwin-loader/Sources/TarwinLoader/ImageLoadRegistration.swift:13`)
    is read by the loader's tests only; no source outside tests makes a
    `SyscallRange` or a `ProcessLaunchContract`
    (`tarwin-task/Sources/TarwinTaskCore/LaunchContract.swift:42`), from
    which `ProcessAccessControlState` would carry the range to a context
    restore (`MachineContextRestore.swift:17`). New since 2550: process
    creation exists in the kernel call context (EX-146), and puts the
    range behind `ProcessLaunchMachine.prepareProcess`
    (`TarwinCallKernel/ProcessCreation.swift:53`, "its ... system-call
    range (§11.2 steps 1 and 3)"), which only test hosts implement; the
    `ProcessImage` it returns has no field for the range, so the
    composition that will conform has to keep it for the trap entry
    itself. `terminateBadOrigin` is still acted on by the probes, the
    W1 bootstrap and the hosted kernel only, and
    `KernelLog.report(_:process:pc:cpu:at:)`
    (`tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift:111`)
    is still called by its tests only.
  - §10.2, unchanged. The two `CallNumbers.swift` are byte for byte the
    same at 4254 (176 numbers; 174 at 2550); the tool is still run by
    hand or by the host suite, not by a build. Rule 3: the user-trap
    probe fills every general register, `v0` to `v31`, `f0` to `f31` and
    the low halves of `xmm0` to `xmm15` before each call and compares
    them after (`tarwin-syscall/tests/UserTrapProbe/boot/*-user.S`). On
    aarch64 and rv64 the probe's kernel half never touches those
    registers and its entry does not save them; on x64 the probe's own
    entry saves them with `fxsave64`. So what is shown is that the
    decoders and the dispatcher keep them, not that the kernel's entry
    or a scheduler restores them. Wider x64 state (`ymm`, `zmm`, mask registers) is not
    compared.
  - §10.3, unchanged: `ArchUserCopy` conforms to `UserCopyPrimitive` on
    the three architectures and is compiled by the two probes only.
    `PortWaitUserOutput`, `ChannelUserInput`, `ChannelUserOutput` and
    `PowerCallUserMemory` have no conformer outside tests, probes, the
    W1 bootstrap and the hosted kernel; `KernelServiceContext` takes the
    two channel protocols as a generic parameter
    (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:187`),
    so its composition must supply the copy.
  - §10.4, unchanged: `PublishedClocks` is constructed by the W1
    bootstrap alone outside tests
    (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`);
    the hosted kernel holds a `TimePageWriter` of its own. LibTessera's
    reader exists (`libtessera/Sources/LibTesseraNative/Time.swift:45`,
    `timeRead` at `:86` answers from the page and calls only when it
    cannot).
  - §10.5, unchanged: `PortRingBackend` and `PortRingAsyncCallBackend`
    are conformed to by tests and the LibTessera probe
    (`libtessera/Tests/TargetProbe/Kernel.swift:242`, a backend that
    refuses every operation); `RingPollMachine` by tests only, and
    `ringPollPass`, `grantRingPolling`, `suspendRingPolling` and
    `resumeRingPolling` are called by tests only (the policy is
    `DedicatedPollingPolicy`,
    `tarwin-power/Sources/TarwinPowerPolicy/RingPolling.swift:6`; see
    section 26).
  - Not rerun in this round: the two target probes
    (`tarwin-syscall/tests/UserTrapProbe/run.sh`,
    `libtessera/Tests/TargetProbe/run.sh`): a run of the first was
    started and was still waiting for the machine's compiler queue when
    this entry was written, so the on-target results above are those of
    the sequences at which they were recorded.

- Folded at 5363 (AH-050, the change of 5296; read, tests not run),
  §10.3 ("only through copy routines that use unprivileged loads and
  stores") on the hosted machine: `HostedUserCopy` has the two bulk members EX-148 added to
  `UserCopyPrimitive`, `loadUserBytes` and `storeUserBytes`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/UserAccess.swift:398`,
  `:409`), one pass a page at a time instead of the boundary's
  word-at-a-time default; a refused store has written the pages before
  the one it stopped at, as the hardware routines do, and `copyOut`
  remains the store that writes nothing when refused
  (`KernelSupportTests.swift`, benchmark
  `testBulkUserCopyDoesNotGrowWithMappedPages`). It changes no finding:
  the gap above (no kernel composition uses the join of the copy
  routines to the call layer) is about the hardware ports and stands.

### §11 Processes, jobs and threads — Mechanism

- Correction at 2430 to the first pass: `tarwin-task` is not kernel code.
  `TarwinTaskTransport`, `TarwinTaskProtocol` and `TarwinTaskHost` are the
  hosted kernel's Mach task host (`tarwin-task/README.md`, TarwinHosted.md);
  `TarwinTaskCore` holds contract types (`JobPolicy`, `LaunchContract`,
  `ThreadSpawnLayout`, `JobFreeze`, `ProcessTermination`) that only the
  hosted kernel and the conformance tests import. No kernel package depends
  on any of it. The earlier citations of `TaskSpawner.swift`,
  `ThreadSpawnLayout.swift` and `JobFreeze.swift` for §11.1 to §11.3 are
  withdrawn; the kernel-side sources are below.
- §11.1: the kernel's job tree is
  `tarwin-object/Sources/TarwinObject/JobTree.swift`: policy `JobLimits`
  (`:3`: processes, threads and handles per process, footprint, CPU share,
  QoS ceiling, jetsam band, I/O rank, entitlement ceiling, kill on close),
  freeze `setFrozen` (`:732`) and the return-to-user gate `returnGate`
  (`:774`), reached from `Job.freeze` and `Job.thaw` in
  `tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:161`.
  Gaps: `JobLimits.cpuShare` has no window ("Maximum share of CPU time over
  a window"; the window is only in `TarwinTaskCore`'s `JobPolicy`), and
  "frozen processes … are first in line for memory reclamation" is
  implemented in `tarwin-mm` (`UserAddressSpace.setFrozen`,
  `MemoryObjectSpace.setReclaimFirst`, decision MM-189; tested by
  `tarwin-mm/tests/TarwinMMTests/FrozenReclaimTests.swift`) but no caller
  exists: the `Job.freeze`/`Job.thaw` path does not call `setFrozen` yet.
  What that caller reads exists: `Job.freeze` and `Job.thaw` kick each
  member process (`CallMachine.kick`), and `KernelTaskSpace.standing(of:)`
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskSpace.swift`,
  over `JobTree.standing`; decision EX-149) answers frozen or not for the
  work the kick queues; tested by `TaskTests.testAKickedProcessReadsItsStanding`
  and `JobTreeTests.testAProcessStandingFollowsEveryAncestor`. The linked
  kernel has no `CallMachine` conformer, so nothing queues that work yet.
- §11.1, policy table read row by row at 2532 (which kernel code reads each
  field of `JobLimits`):
  memory limit, every ancestor checked before a footprint grows
  (`JobTree.swift:644`, `resizeFootprint`);
  QoS ceiling (`tarwin-object/Sources/TarwinObject/ProcessExecution.swift:531`);
  limits: processes (`JobTree.swift:615`, `attach`), threads per process
  (`ProcessExecution.swift:532`), handles per process
  (`ProcessExecution.swift:201`, `:442`);
  entitlement ceiling (`ProcessExecution.swift:260`);
  kill on close (`JobTree.swift:763`, `lastHandleClosed`).
  **Gaps:** three fields are stored and narrowed by a child but read by
  nothing. `jetsamBand` never reaches the victim index of §13.10
  (`tarwin-mm/Sources/TarwinMM/Pressure.swift:363`, whose bands come from
  its caller); `ioRank` never reaches the request queues of §20.2; `cpuShare`
  never reaches `tarwin-sched`, so no job is held to a share of CPU time.
  The three are now readable per process, as narrowed by every ancestor,
  through `KernelTaskSpace.standing(of:)` (`ProcessStanding`; decision
  EX-149), and `Job.setPolicy` kicks the processes beneath a job whose
  policy changed (`JobControlCalls.swift`, `Job.setPolicy`), so the
  consumers can be told; the gap that remains is the composition: no
  `CallMachine` conformer in the linked kernel passes the standing to
  `Pressure`, the request queues or the scheduler.
  The call cannot set four of the rows either: the 64-byte `JobPolicy` of
  16-libtessera.md has no jetsam band, I/O ceiling, entitlement ceiling or
  kill on close, so `Job.create` and `Job.setPolicy` copy them from the
  parent (`JobControlCalls.swift:33`, `:88`) and every job has the root
  job's values. See open question 10.
- §11.2: the Launcher's operation is the private call `Process.create`
  with `Process.start` (EX-146):
  `tarwin-syscall/providers/Sources/TarwinObjectCalls/ProcessCreationCalls.swift`
  decodes it and
  `tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift`
  runs it on `KernelTaskContext` (EX-147): the `Launch` resource is proved
  by identity, the process is made in the named job with its handle table,
  the main thread is admitted and held, the identity and entitlements are
  recorded, and the bootstrap channel becomes the child's one handle. Host
  tests and benchmark: `ProcessCreationTests`, `ProcessCreationBenchmarks`.
  `Process.launch` (the application's request,
  `tarwin-syscall/providers/Sources/TarwinKernelCalls/ProcessLaunchCalls.swift`)
  is the Launcher service's to answer.
  (This entry landed with the change, at 2744, and was read against its
  sources at 2750: the two calls are a private bank the specification
  does not name, recorded as EX-146 in `tarwin-syscall/decisions.md`;
  the one conformer of `ProcessLaunchMachine` is the host test machine,
  `tarwin-syscall/providers/Tests/TarwinCallKernelTests/Host.swift:502`.)
  **Gap.** Rule 1's memory and architecture steps (address space, loading
  through §7.2, keys, tagging mode, `vscale`, shadow-stack configuration,
  system-call range) are `ProcessLaunchMachine.prepareProcess`, which no
  linked kernel implements yet; the pieces exist apart: per-architecture
  first user state (`tarwin-arch-*/Sources/*/InitialState.swift`), the
  loader's system-call range
  (`tarwin-loader/Sources/TarwinLoader/SystemCallRange.swift:22`),
  pointer-authentication keys
  (`tarwin-security/random/Sources/TarwinProcessKeys/ArmProcessKeys.swift:7`).
  No boot path binds a `ResourceDirectory` to the task space
  (`KernelTaskSpace.bind(resources:)`), and no Launcher service calls it.
- §11.3: guard of at least 64 KiB
  `tarwin-object/Sources/TarwinObject/ProcessExecution.swift:33`
  (`ThreadLaunch.minimumGuardBytes`), checked by
  `tarwin-syscall/providers/Sources/TarwinObjectCalls/ThreadCreationCalls.swift:79`
  (whose `ThreadCreationContext` is met by `KernelTaskContext` since EX-139,
  `tarwin-syscall/providers/Sources/TarwinCallKernel/ThreadSpace.swift`; the
  proof of the mapping and guard is `CallMachine.prepareThread`, which no
  linked kernel implements yet). Rule 2's
  shadow stack of one eighth, at least 16 KiB:
  `tarwin-arch-x64/Sources/TarwinArchX64/Security.swift:115`,
  `tarwin-arch-rv64/Sources/TarwinArchRv64/Security.swift:57`,
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/InitialControlStack.swift`.
  To verify: a thread-creation path that allocates it; none calls these
  outside the architecture packages.
  Rule 3 is the entry for §12.10 (section 12). Rule 4, at 2532: the first
  user state of each architecture puts the TCB address in the thread
  pointer register after checking that it is aligned, mapped as data and
  outside the stack and its guard
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/InitialState.swift:45`,
  `TPIDR_EL0`; `tarwin-arch-x64/Sources/TarwinArchX64/InitialState.swift:54`,
  FS base; `tarwin-arch-rv64/Sources/TarwinArchRv64/InitialState.swift:73`,
  `tp`), and it is part of the saved frame
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/TrapFrame.swift:81`).
- §11.2 rule 3: five keys from the kernel generator, one bank per process
  (`ArmProcessKeys.swift:7`, `ProcessExecution.swift:458`,
  `issueArmKeys`); nothing but tests and the probe below constructs one.
- §11.5: `TarwinObject.ExitReason` (`ProcessExecution.swift:3`), the
  `TERMINATED` signal (`ProcessExecution.swift:667`, `:735`) and the
  job gate above. Since EX-136 the native path is
  `KernelTaskSpace.settle`
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskSpace.swift`):
  every handle closed, the process detached from its job, `TERMINATED`
  published on the process and on each job emptied for good, references
  released; `KernelTaskContext` (`TaskContext.swift`) conforms to
  `ExitingProcessContext`, `ProcessControlContext`, `JobControlContext`,
  `CurrentProcessContext`, `CurrentThreadContext` and `ThreadExitContext`
  (`providers/Tests/TarwinCallKernelTests/TaskTests.swift`,
  `TaskBenchmarks.swift`). The address space is handed to
  `CallMachine.terminated(process:)` on the same path. Since EX-139
  `KernelTaskContext` also meets `ThreadCreationContext` and
  `ThreadManagementContext` over `KernelThreadSpace`
  (`TarwinCallKernel/ThreadSpace.swift`, tests in
  `providers/Tests/TarwinCallKernelTests/ThreadTests.swift`). Still a
  **Gap:** `ObjectWaitAsyncContext` has no native conformer, and no linked
  kernel conforms to `CallMachine`'s `kick`, `stop`, `exitCurrentThread`,
  `terminated`, `prepareThread`, `discardThread`, `started` and `apply`. The hosted kernel
  implements `ExitingProcessContext` too
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/ProcessLifecycle.swift:280`).
  Two probes implement it for one process: `tarwin-syscall/tests/ExecutionProbe/Probe.swift:89`
  feeds the dispatcher a saved program counter, and
  `tarboot/tests/VHEProbe/ExitProbe.swift:7` takes one `SVC` from EL0 on
  QEMU into the exit provider and acknowledges the exit on the scheduler
  stack.
- Not cited before 2532: `tarboot/tests/VHEProbe` (aarch64, one CPU at EL2
  with VHE, on QEMU). By its `README.md` it runs unsigned code at EL0 on
  the user stack with its thread pointer, GCS and five pointer-authentication
  keys, takes `SVC`s through the private dispatcher, reaches the
  current-process and exit providers, reads the time page of Appendix A.2
  at EL0 and copies through unprivileged loads and stores with fault
  recovery. It states what it is not: no signed image, no first entry of
  `tessera.init`, no scheduler, no second CPU. It is evidence for parts of
  §10.1, §11.3, §11.5, §13.5 and §17, on one architecture. Not rerun for
  this audit: it needs `EMBEDDED_SWIFTC` and QEMU 11.1; the audit machine
  has QEMU 6.2.
- §11.4: handler chain `tarwin-object/Sources/TarwinObject/ExceptionDelivery.swift:80`;
  backtrace `ExceptionBacktrace.swift:22`. Rule 2's runtime codes
  (`TIR-RT-0012`, `-0013`, `-0014`, `-0021`, `-0032`, and the trap-site code)
  come from the fault cause: `ExceptionDelivery.swift:24` (the mapping in
  `tarwin-task/Sources/TarwinTaskCore/ExceptionRouting.swift:25` is the
  hosted kernel's, see the correction above).
  Native delivery (decisions EX-151 to EX-153):
  `tarwin-syscall/providers/Sources/TarwinCallKernel/ExceptionSpace.swift`
  keeps the lanes and the exchanges in flight, and
  `ExceptionRaise.swift` (`KernelTaskContext.raise`) walks the route, holds
  the faulting thread until a handler answers, and at the end records the
  crash and terminates the process; tests
  `providers/Tests/TarwinCallKernelTests/ExceptionTests.swift`.
  **Gaps:** `ExceptionMachine` (the channel write and the crash record) has
  only the test host as conformer; no trap handler of the linked kernel
  calls `raise` (see the §18.4 entry, gap (a)); no provider calls
  `KernelExceptionSpace.bind`, so `Crash.setReporter` and the `Debug`
  resource do not yet fill a lane.
- Folded at 3525 (the changes of 3033 and 3034; read, not run).
  `JobTree.forEachJob`
  (`tarwin-object/Sources/TarwinObject/JobTree.swift:834`) visits every
  live job, the root included, by passing over every slot of the job
  table. Its one caller is the hosted kernel's footprint audit
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryFootprint.swift:487`).
  It answers no clause of §11; it is recorded because its cost is the
  table's capacity, not the number of jobs asked about, so it is fit
  for an audit pass and not for a call path (§11.3's controls walk the
  subtree through the child and member lists instead).
- Re-read clause by clause, caller by caller, at 4230 (sources only;
  no test was run). What changed since 2532 and what did not:
  - §11.1: unchanged. `JobLimits.cpuShare` still has no window;
    `jetsamBand`, `ioRank` and `cpuShare` are still read by nothing but
    `JobTree.standing` (`tarwin-object/Sources/TarwinObject/JobTree.swift:815`),
    whose one caller, `KernelTaskSpace.standing(of:)`
    (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskSpace.swift:605`),
    has no caller; `UserAddressSpace.setFrozen`
    (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1507`) has no caller,
    so "frozen processes … are first in line for memory reclamation"
    still holds in `tarwin-mm`'s tests only.
  - §11.2: LibTessera now has the Launcher's two calls
    (`libtessera/Sources/LibTesseraNative/Launcher.swift`, LT-029; section
    31), and the loader's part of `prepareProcess`, the entitlement
    record of an admitted executable whose instance is executable, is
    `KernelProtectedData.prepareProcess`
    (`tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ImageInstance.swift:189`;
    sections 7 and 25). **Gap, unchanged:** `ProcessLaunchMachine` is
    conformed to by the two test machines only
    (`tarwin-syscall/providers/Tests/TarwinCallKernelTests/Host.swift`,
    `libtessera/Tests/LibTesseraNativeTests/TaskKernelTests.swift:773`);
    `KernelTaskSpace.bind(resources:)` (`TaskSpace.swift:203`) has no
    caller; and no source outside tests and benchmarks constructs a
    `KernelTaskSpace`, a `KernelThreadSpace` or a `KernelTaskContext`,
    so no kernel has a root job. Rule 2 ("The Launcher returns a
    `Process` handle and a private channel to the parent") is the
    Launcher service's, which does not exist.
  - §11.3: unchanged. The shadow-stack sizes of rule 2 are still called
    by nothing outside the architecture packages, and
    `CallMachine.prepareThread` has no conformer in a kernel.
  - §11.4, rule 1 ("delivered as exception messages to the thread's
    exception channel, then the process's, then each ancestor job's,
    then the system crash handler, until one resumes or terminates the
    thread"). **Gap.** The order is `ExceptionRouteCursor`
    (`tarwin-object/Sources/TarwinObject/ExceptionDelivery.swift:114`),
    which names destinations (thread, process, each job upward, the
    crash handler); the handler behind each is a closure of the caller
    (`deliverException`, `:172`). Nothing more exists: (a) no thread,
    process or job state has an exception channel (no field or type
    named for one in any package but the hosted kernel's contract types,
    `tarwin-task/Sources/TarwinTaskCore/JobContract.swift`), and neither
    Tarwin.md nor LibTessera.md has a call that sets one: see open
    question 27; (b) `deliverException`, `ExceptionRouteCursor`,
    `ExceptionMessage` and `collectFramePointerBacktrace`
    (`ExceptionBacktrace.swift:81`) are named by no source outside
    `tarwin-object` and its tests; (c) no source turns an architecture's
    user-fault kind (`ArmUserExceptionKind`, `X64UserExceptionKind`,
    `RvUserExceptionKind`) into an `ExceptionCause`
    (`ExceptionDelivery.swift:4`): the three kinds do not tell a page
    fault with no mapping from a permission fault, a stack-protector
    failure or a fault at a guard region, which are the memory manager's
    and the trap table's to tell, and nothing joins them. The linked
    kernel halts on a user fault (section 18.4, gap (a)), which no user
    thread can yet reach.
  - §11.4, rule 2 ("and the code in the trap-site table for TIR
    traps"). **Gap.** The loader validates `.tirtrap` and exposes it as
    a cursor in offset order (`ImageTrapCursor`,
    `tarwin-loader/Sources/TarwinLoader/ImageExceptionTables.swift:13`);
    `ImageTrapCursor` and `ImageTrapEntry` are named by no source
    outside that file, so no kernel source finds the code of a faulting
    address, and `ExceptionCause.tirTrap(code:)` is constructed by tests
    only. The other five codes are constants of the cause
    (`ExceptionDelivery.swift:24`). The message's registers and
    backtrace are buffers its maker supplies (`:52`); see (b).
  - §11.4, rule 3 ("When nothing handles an exception, the process
    terminates and the crash handler records a crash report"). **Gap.**
    `deliverException` returns `processTerminatedUnhandled` after
    calling its `recordCrash` closure; no source ends a process on that
    outcome. `ExitReason.crashed`
    (`tarwin-object/Sources/TarwinObject/ProcessExecution.swift:3`) is
    passed by no source: the three `TaskExit` values made outside tests
    are `exited` (`ProcessExitCalls.swift:25`), `killed`
    (`ProcessControlCalls.swift:42`, `ProcessCreation.swift:211`) and
    `jobKilled` (`ProcessExecution.swift:693`, `:721`). `Crash.setReporter`
    (LibTessera.md section 20.2) is decoded
    (`tarwin-syscall/providers/Sources/TarwinObjectCalls/ThreadExitCalls.swift:53`)
    and `CrashReporterContext` (`:47`) is conformed to by a test only.
    The report itself is section 28.4's entry.
  - §11.4, rule 4 ("There are no signals"): nothing to find; no signal
    call number exists (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`).
  - §11.5 ("or by jetsam"). **Gap.** `ExitReason.outOfMemory` is passed
    by no source: the pressure thread hands each victim it chooses to
    `MemoryPressureMachine.terminate`
    (`tarwin-mm/Sources/TarwinMM/PressureThread.swift:169`, called at
    `:285`), which a test and the conformance guest
    (`conformance/guest/Sources/GuestCases/MemoryFaultEntry.swift:789`)
    conform to, and no source calls
    `KernelTaskSpace.terminate` (`TaskSpace.swift:649`) for one. The other three causes and the
    four consequences ("Its handles are closed, its memory released,
    its observers notified with `TERMINATED`, and its job's accounting
    updated") are `KernelTaskSpace.settle` (`TaskSpace.swift:672`) as
    recorded above; "its memory released" is
    `CallMachine.terminated(process:)`, which no kernel implements.

### §12 Scheduling — Mechanism

- TS-136, TS-137, §12.7, §12.8, §17.2 (composition): `tarwin-sched/sched-kernel`
  (`TarwinSchedKernel`) is the SMP composition as a product a kernel can
  link: `KernelScheduler` (`Sources/TarwinSchedKernel/KernelScheduler.swift`,
  `Threads.swift`) over `KernelSchedulerPlatform` (`Platform.swift`). It
  runs hosted with host threads as processors
  (`sched-kernel/tests/TarwinSchedKernelTests`), and
  `sched-kernel/check-embedded.sh` instantiates every operation for the
  three targets under the kernel profile. The SMP scheduling probes under
  `tarwin-sched/tests` run it on four processors of aarch64, rv64 and x64
  on QEMU (TS-138): `SMPSchedulingProbe/Scenario.swift` is its platform
  and holds no scheduler code of its own. What stands: no linked kernel
  composes it (`tessera/build/tarwin-kernel` still runs one processor on
  its own queue). `sleep(until:)` is the first
  caller of `timerTolerance(forSchedulingClass:)` (open question 19; the
  system-call waits that take no slack do not call it yet).
- Read against its sources at 7531 (the entry above, written by the
  change of 7434); it stands, and its tests were run here
  (`KernelSchedulerTests`, 10 tests, and `KernelSchedulerBenchmarks`,
  4 tests, passed; `check-embedded.sh` was not run). No source outside
  `tarwin-sched/sched-kernel` names `TarwinSchedKernel`,
  `KernelScheduler` or `KernelSchedulerPlatform` (searched every
  `.swift` and `.sh` file of `tessera-packages`), so the only
  conformers of the platform are the two of its tests. What the module
  does not yet do of the sections it cites:
  - **Gap, §12.8** ("and periodically within clusters"):
    `balance(cluster:)` (`Threads.swift:353`) is one round, and nothing
    in the module calls it; no period is armed on any timer queue, so
    periodic balancing happens only if the linking kernel schedules it,
    and the boundary does not say so.
  - **Gap, §12.7 rule 2** ("The idle governor chooses CPU idle states
    from predicted idle duration and the wake-up latency the current
    QoS mix tolerates"): `idle()` (`KernelScheduler.swift:512`) ends in
    `Platform.waitForInterrupt()`, which takes no argument
    (`Platform.swift:94`, "The idle governor's state goes here"). The
    module has just computed the processor's next wake in `settle` and
    knows its run queue's classes, and passes neither on, and it does
    not call `selectIdleState`; a platform has to find both again.
  - **Gap, §12.7 rule 1** (frequency "chosen per cluster by the
    scheduler"): the module runs no frequency pass
    (`runClusterFrequencyPass` has no caller in it); `withCoordinator`
    (`KernelScheduler.swift:267`) is left for the kernel to do so.
  - **§12.9** ("MUST NOT exceed 20 µs"): this is the first non-test
    source that puts a lock's hold through `PreemptionBudgetMonitor`
    (`lock`, `unlock`, `KernelScheduler.swift:295`, `:313`), which
    narrows the composition gap recorded below. An exceeded window is
    counted (`disabledWindowsOverBudget`) and handed to
    `Platform.preemptionWindowClosed`, whose default does nothing
    (`Platform.swift:130`); no test reads the counter. Two things make
    the window grow with load: it opens before the lock is taken, so
    it includes the wait for a lock every processor shares; and
    `interruptThreadWork` (`:486`) wakes every due sleeper of the
    processor, each through wake placement, in one window with no
    bound on their number. `testInterruptThreadWorkBenchmarkAtThreadLimit`
    measures the interrupt with nothing due, so neither is measured.
- §12.2: fairness and starvation bound
  `tarwin-sched/Sources/TarwinSched/BootstrapCPU.swift:124`.
- §12.3: 90% admission `Reservation.swift:8`. §12.4: `WorkInterval.swift:4`.
  §12.2 rule 2: priority −16 to +15 and slice 1 to 20 ms, default 3 ms,
  `Dispatch.swift:95`, `BootstrapCPU.swift:600`. §12.3 rule 2: an exhausted
  budget runs as `UserInteractive` `Dispatch.swift:33`. §12.6 rule 2:
  `Placement.swift:43`.
- **Gap, §12.3 rule 3** ("a job's policy can cap the total budget its
  processes may reserve"): the scheduler's side exists. `JobReservationLedger`
  (`tarwin-sched/Sources/TarwinSched/JobReservation.swift`, TS-117) keeps
  each job's cap and its subtree's reserved total at the job tree's index
  and gives the admission its `jobUsedPpb`/`jobLimitPpb`; its tests drive a
  real run queue's `reclassifyDeadline` with it. What remains is
  composition outside the scheduler: the kernel's job policy `JobLimits`
  (`tarwin-object/Sources/TarwinObject/JobTree.swift:3`) has no cap field
  (the field exists only in `TarwinTaskCore`'s `JobPolicy.realtimeLimitPpb`),
  and no source outside tests constructs the ledger or passes a job's
  values or a process's entitlement to the admission. (The hosted kernel
  passes the constants `jobUsedPpb: 0, jobLimitPpb: 1_000_000_000,
  entitled: true`,
  `tessera/build/tarwin-hosted/Sources/TarwindKernel/Scheduling.swift:71`.)
  The entitlement's two names are one entitlement since TW-025 (§25.4).
- **Gap, §12.9** ("Preemption is disabled only while a spinlock is held and
  in per-CPU critical sections, which MUST NOT exceed 20 µs on reference
  devices; the continuous-integration tracing checks this"): the
  scheduler's side exists. `PreemptionAccountedMask`
  (`tarwin-sched/Sources/TarwinSched/PreemptionBudget.swift`, TS-118) is an
  interrupt mask that reports every hold of a kcore interrupt-masking spin
  lock built over it, and every per-CPU section, to the processor's
  `PreemptionBudgetMonitor`, and hands each closed window to the
  composition as a `PreemptionWindow`; the package tests run it under
  kcore's real `InterruptMaskingSpinLock` and
  `InterruptMaskingTicketSpinLock`. What remains is composition outside
  the scheduler: no kernel composition instantiates its locks over the
  accounted mask, and no trace event in `tarwin-trace` carries a
  `PreemptionWindow`, so no continuous-integration run checks the bound
  yet. The multiprocessor scheduling probe measures its one scheduler
  lock with the monitor directly.
- §12.5: donation in `tarwin-sched` and `tarwin-ipc`. §12.6:
  `FirmwareModel.swift:2`. §12.7: `SchedulerHeart.swift:200`. §12.8:
  `PowerAndBalance.swift:511`; wake-up placement reads the placement board
  (`PlacementBoard.swift:33`, `SMPCoordinator.swift:909`, TS-109) and costs
  the same on 16 and 4,096 CPUs
  (`SMPWakePlacementTests.testWakeCostIsIndependentOfCPUCount`), and so
  does idle pull (TS-110,
  `SMPIdlePullTests.testPullCostIsIndependentOfCPUCount`). The
  coordinator's reclassify, remove, deadline and work-interval operations
  take the thread's CPU from its owner and search no queue (TS-111,
  `SMPResidentTests.testThreadMutationCostIsIndependentOfCPUCount`).
  Periodic balancing takes its donor and its destination from the board
  too (TS-112, `SMPCoordinator.swift` `balanceCluster`,
  `SMPPeriodicBalanceTests.testBalanceCostIsIndependentOfClusterSize`).
  Neither visits more than a bounded number of ready threads of each class
  on a donor (TS-113, `BootstrapCPU.swift`
  `forEachReadyMigrationCandidate`,
  `RunQueueScaleTests.testBoundedMigrationVisitCostIsIndependentOfQueueLength`,
  `SMPIdlePullTests.testPullReachesAMovableClassBehindManyImmovableThreads`).
  §12.9: `PreemptionBudget.swift:17`; on
  aarch64 the exception exit path moves a frame to the interrupted thread's
  kernel stack and runs thread work there (decision AA-046,
  `tarwin-arch-aarch64/tests/PreemptionProbe/run.sh` preempts kernel and
  user threads and sleeps in a system call on QEMU). x64 has the same path
  (decision AX-049, `tarwin-arch-x64/tests/PreemptionProbe/run.sh`, on the
  local APIC timer). rv64 has it too (decision AR-053,
  `tarwin-arch-rv64/tests/PreemptionProbe/run.sh`, on the supervisor timer).
  `tarwin-sched/tests/Aarch64SchedulingProbe/run.sh` runs kernel threads
  under `SchedulerHeart` on that path on QEMU, preempted only by the EL2
  timer programmed from the scheduler's next event and the timer queue's
  next wake (TS-108): no timer interrupt for a lone or idle CPU, equal and
  weighted shares, a higher class running at once on wake, the Default
  starvation bound, deadline releases ahead of UserInteractive, budget
  exhaustion and the 90% refusal.
  `tarwin-sched/tests/Rv64SchedulingProbe/run.sh` runs the same scenario
  (`tarwin-sched/tests/SchedulingProbe/Scenario.swift`, TS-114) on the
  rv64 path, on the supervisor timer, and
  `tarwin-sched/tests/X64SchedulingProbe/run.sh` on the x64 path, on the
  local APIC's TSC-deadline timer under KVM with stolen time left out of
  its clock (TS-115).
  `tarwin-sched/tests/Aarch64SMPSchedulingProbe/run.sh` runs
  `SchedulerSMPCoordinator` over four processors' run queues on QEMU
  (`tarwin-sched/tests/SMPSchedulingProbe/Scenario.swift`, TS-116), each
  processor on its own EL2 timer and told of changes to its run queue by
  the reschedule interrupt: wake placement on distinct idle processors
  with no timer interrupt on a processor that runs one thread, an idle
  processor pulling a waiting thread, a UserInteractive thread running at
  once on every wake-up with a Default thread on every processor, threads
  kept off processors out of placement and spread again by periodic
  balancing, deadline releases and budgets across processors, and
  admission against the cluster ledger. It reports the longest
  interrupts-masked window under the scheduler lock through
  `PreemptionBudgetMonitor` in instruction-counted time, which is not a
  §12.9 measurement.
  `tarwin-sched/tests/Rv64SMPSchedulingProbe/run.sh` runs the same
  scenario on four rv64 harts (TS-119), started by the architecture's
  hart-start client and each on its own supervisor timer; the reschedule
  interrupt there is the supervisor software interrupt, not the
  interrupt-file message the kernel sends, which the installed emulator
  cannot deliver.
  `tarwin-sched/tests/X64SMPSchedulingProbe/run.sh` runs it on four x64
  CPUs under KVM (TS-120), started with INIT and startup interrupts, each
  on its own TSC-deadline timer and told of changes by the kernel's
  reschedule interrupt; its clock is the raw time-stamp counter, and a
  run the host disturbed is repeated or reported as not executed. Gap:
  the probes run kernel threads only, the multiprocessor rv64 run does
  not exercise the kernel's own interprocessor interrupt, and the x64
  one passes only when the host leaves its CPUs on the processors long
  enough. §12.10:
  `LazyExtendedVector.swift:3`.
- §25.8 core scheduling: sibling run queues share
  `tarwin-sched/Sources/TarwinSched/CoreIsolation.swift:22` and apply
  "same job or idle" at selection (`BootstrapCPU.admitToCore`, TS-101);
  wake placement prefers a same-job core (`Placement.swift:38`).
  `tarwin-sched/Sources/TarwinSched/CoreTopology.swift:71` attaches the
  sibling queues of every multithreaded core of a leaking model from the
  firmware topology and the hardening decision, and settles one core per
  scheduler operation (TS-102).
- §8.3 kernel stack: the run queue is initialized and borrowed in place
  (TS-107); `tarwin-sched/tests/bootstrap-stack.sh` holds every function
  of the module to a 4 KiB static frame on the three ISAs. It measures
  frames, not the depth of a call chain.
- §12.11: the scheduler measures its own side (TS-125). A run queue stamps
  a wake-up (`BootstrapCPU.wake(_:now:owedAt:)`, `takePendingWake`), the
  heart reports it when the thread first runs
  (`SchedulerMachine.schedulerMeasure`, `SchedulerHeart.performSwitch`),
  and `tarwin-sched/Sources/TarwinSched/TargetMeter.swift` turns the
  reports into the table's figures: `SchedulerTargetMachine` wraps a
  machine, `SchedulerTargetMeter.report()` answers the 99th and 99.9th
  percentiles and the switch means, `misses(of: .specified)` the verdict.
  Tests: `TargetMeterTests`. The uniprocessor probes run under it and
  print `meter.*` figures over every wake-up of the run.
- Gaps: §12.11 targets are unmet as far as anyone knows: no run on the
  reference device, and no kernel composition wraps its machine in the
  meter, supplies the clock and process identity, or passes a timer's
  deadline as `owedAt`. The aarch64 probe
  prints wake-up latency, release jitter and switch cost in
  instruction-counted emulator time, 16 ns an instruction, so they are
  instruction counts of `-Osize` code and not reference-device times:
  about 4,400 instructions from the timer interrupt to the woken thread
  running, 5,400 to a deadline release, and 3,400 for a yield, of which
  about 1,400 are the scheduler's choice, 600 its next-event computation
  (`competitorEventEnd` alone near 300) and the rest clock conversion and
  timer programming. The boot path does
  not call `SchedulerCoreTopology.build` yet: it has to pass the required
  `coreScheduling` mitigation
  (`tarwin-security/Sources/TarwinSecurity/Hardening.swift:132`) and each
  CPU's `vulnerableToSiblingLeak` to it.

- Re-read clause by clause at 2524 against `tarwin-sched/Sources/TarwinSched/`.
  §12.1: the seven classes are `SchedClass` (`Dispatch.swift:1`), `Idle`
  lowest and `Deadline` highest; "throttled under thermal pressure" is
  `ThermalThrottlePolicy` (`PowerAndBalance.swift:232`, applied by
  `SchedulerHeart.applyThermalThrottlePolicy`, `SchedulerHeart.swift:355`).
  §12.2 rule 1: the three bounds, 100 ms, 250 ms and 1 s, are
  `starvationBound` (`Dispatch.swift:12`), served through a ready-age heap
  per bounded class (`BootstrapCPU.swift:223`). Rule 3: the waiter and
  owner graph is `WaitPropagation.swift` (`begin` `:265`, `end` `:512`,
  `propagatedClass` `:538`). §12.4: the boost before a miss is
  `boostNeeded` (`WorkInterval.swift:226`). §12.6 rule 1: ACPI CPPC and
  the device tree's `capacity-dmips-mhz` (`FirmwareModel.swift:5`, `:127`,
  `:108`); rule 2: `Utility` on a performance core only when it is idle
  with thermal headroom, `Background` never (`Placement.swift:43` to
  `:45`); rule 3: a CPU lacking a required feature is no candidate
  (`SMPCoordinator.swift:900`). §12.7 rule 1: decayed utilization plus QoS
  boost and work-interval demand under an absolute thermal ceiling
  (`PowerAndBalance.swift:19`, `:65`, `:122`); rule 2: `selectIdleState`
  (`PowerAndBalance.swift:302`) takes the predicted idle time and the
  tolerated wake latency. §12.10 rule 2: the bracket is
  `SchedulerHeart.enterKernelFloatingPoint` (`SchedulerHeart.swift:210`)
  and its leave. **Gaps**, all of composition: the bracket has no caller
  outside the conformance guest
  (`conformance/guest/Sources/GuestCases/Scheduling.swift:772`);
  `SchedulerMachine` is conformed to only by the guest, the scheduling
  probes and the package's own accounting wrapper
  (`CPUAccountingMachine.swift:36`), so no kernel drives a frequency, an
  idle state or a thermal policy through it; `buildCPUCapacityModels`
  (`FirmwareModel.swift:304`) is called by no source outside
  `tarwin-sched` and tests, so no firmware table reaches the model. The two gaps
  above (§12.3 rule 3, §12.9) are now composition gaps only (TS-117,
  TS-118).
- At 2594 (AH-031, landed at 2588), §12.6 rule 1, §12.7 rule 1 and §26.4
  rule 1: the hosted machine has the hardware side of cluster frequency.
  `installClusters`, `requestFrequency` and `imposeFrequencyLimit`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/OperatingPoints.swift:187`,
  `:254`, `:299`) describe clusters with the operating points firmware
  gives, apply a request one transition latency later, hold a cluster
  below what was asked for, and count the time at each point
  (`operatingPointResidency`, `:317`), which is what §26.5's run time per
  frequency would be checked against; tests
  `tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/OperatingPointTests.swift`.
  **Gap:** no source outside `tarwin-arch-hosted` calls any of them (searched
  for `installClusters`, `requestFrequency`, `HostedOperatingPoint`), so
  the governor's choice (`selectFrequency`, `PowerAndBalance.swift:126`)
  still reaches no actuator, hosted or real. The three target ports have
  none at all: no source under `tarwin-arch-aarch64`, `tarwin-arch-x64`,
  `tarwin-arch-rv64` or `drivers/` writes a performance request (searched
  for CPPC desired performance, HWP, `PERF_CTL`, SCMI performance levels
  and "frequency"), so §12.7 rule 1 cannot yet change a frequency on a
  target.
- At 2636 (TS-121), §12.6 rule 1, §12.7 rule 1 and §26.4 rule 1: the
  governor's choice reaches the hosted clusters. `SchedulerFrequencyHardware`
  (`tarwin-sched/Sources/TarwinSched/FrequencyControl.swift:12`) is the
  boundary a port conforms; `ClusterFrequencyControl.apply` (`:96`) asks the
  hardware once per changed point, asks again after a refusal and keeps the
  thermal ceiling when the governor selects nothing;
  `runClusterFrequencyPass` (`:169`) is the whole pass. Tests
  `tarwin-sched/tests/TarwinSchedTests/FrequencyControlTests.swift`, with the
  pass measured at 16 and at 4,096 CPUs. `tarwin-sched/hosted`
  (`Sources/TarwinSchedHosted/HostedScheduling.swift`) conforms
  `HostedSchedulerMachine` to `SchedulerMachine` (`:7`), so the hosted
  machine is a fourth conformer, and drives `HostedMachine.requestFrequency`
  (`:13`); `Tests/TarwinSchedHostedTests/HostedSchedulingTests.swift` runs
  real run queues on hosted CPUs: load raises a cluster's delivered
  frequency one transition latency later, a ceiling lowers it, idleness
  brings it down, the machine's residency per point agrees with the
  requests, and the idle governor's state is the state the CPU sleeps in
  and wakes from within the resident class's tolerance. **Gaps:** the
  hosted kernel (`tessera/build/tarwin-hosted`) does not yet run the pass,
  and the three target ports still have no frequency hardware to conform,
  as the entry above says; nothing derives the ceiling from a thermal zone.
- At 2674 (TS-122), §8.3 against §12.6: the coordinator is some 57 KiB
  and its only initializer built it on the stack (a 65,760-byte frame on
  aarch64, found when `tests/StackFrames.swift` first instantiated it).
  `SchedulerSMPCoordinator.compose(at:cpus:board:)`
  (`tarwin-sched/Sources/TarwinSched/SMPCoordinator.swift`) composes it in
  the caller's storage; `tests/bootstrap-stack.sh` holds it and the
  frequency pass to 4 KiB frames on three instruction sets, the
  multiprocessor probes compose in place (aarch64 and rv64 runs pass; the
  x64 run was not rated at this sequence, the host having taken its CPUs),
  and `SMPCoordinatorTests.testComposingInPlaceGivesTheSameCoordinatorAndRefusesTheSameTopologies`
  checks it against the initializer. **Gap:** the stack gate instantiates
  only these two coordinator operations; wake placement, idle pull and
  periodic balance are generic and their specializations are not yet
  measured there.
- At 2718, §8.3: closed. `tests/StackFrames.swift` now also instantiates
  wake placement (`wake`), idle pull (`pullIntoIdleCPU`), periodic
  balance (`balanceCluster`) and the thread operations (`createDeadline`,
  `reclassifyDeadline`, `reclassify`, `removeThread`) over caller-owned
  environments and ledger, and `tests/bootstrap-stack.sh` fails when any of
  the six entries is missing from the measurement. Largest static frame of
  the module and these specializations: 2,256 bytes on aarch64 and rv64,
  2,016 on x64. It still measures frames, not the depth of a call chain.
- At 2719 (TS-123), §12.7 rule 1 and §26.4 rule 1: a thermal zone caps a
  cluster's frequency on the hosted machine. `ClusterThermalFrequency`
  (`tarwin-sched/hosted/Sources/TarwinSchedHosted/ThermalFrequency.swift`)
  gives the zone registry's evaluation
  (`tarwin-power/Sources/TarwinPower/ThermalZones.swift` `evaluate`) to the
  power governor and runs the frequency pass under its `maximumHz`; the
  step carries the class caps for the run queues, those of the next step
  of the order when the cap was not kept.
  `Tests/TarwinSchedHostedTests/ThermalFrequencyTests.swift` runs it on
  hosted CPUs: a firmware zone's temperature takes a loaded cluster from
  its fastest point down band by band and back, a refusing hardware
  brings the next restriction at once, the power service's ceiling lowers
  a cool cluster, and a zone that stops reporting is Critical; the pass
  costs the same on 8 and 256 CPUs. **Gaps:** the hosted kernel
  (`tessera/build/tarwin-hosted`) runs neither pass and the three target
  ports have no frequency hardware; the caps reach the run queues since
  TS-124, below.
- After 2721 (TS-124), §26.4 rule 1 and §12.1: the class caps reach every
  run queue of the cluster. `SchedulerSMPCoordinator.applyThermalThrottle`
  (`tarwin-sched/Sources/TarwinSched/ClusterThrottle.swift`) installs them
  on each queue and names the CPUs whose caps changed, which choose again
  on their reschedule interrupt; `ClusterThermalFrequency.pass` calls it
  when the caps change. Caps stated again keep their window, tighter caps
  over the same window count the service already had, and caps stated
  inside a kernel floating-point bracket apply at its end.
  `tests/TarwinSchedTests/ClusterThrottleTests.swift` and
  `ThermalThrottleTests.swift` cover the cluster step, a refusing queue,
  the bracket and the window rules, with the cost on 16 and 4,096 CPUs;
  the hosted test now has a Utility thread taken off its CPU at Serious
  and running again when the zone cools. **Gaps:** the hosted kernel runs
  no thermal pass, so nothing sends the reschedule interrupt outside the
  tests, and the three target ports have no frequency hardware.
- Re-read clause by clause, caller by caller, at 3778. No gap closed.
  The status stays Mechanism: every clause has code and tests in
  `tarwin-sched`, and no kernel composition runs it. Each symbol below
  was searched for in the sources of every package and of `tessera/build`,
  outside tests, the fuzz targets, the probes and the conformance guest.
  Citations of the first bullets have moved: the starvation bounds are
  `Dispatch.swift:12`, the range check of priority and slice
  `Dispatch.swift:96`, thread creation `BootstrapCPU.swift:609` and
  `SchedulerHeart.swift:441`, `canAdmit` `Reservation.swift:25`,
  `WorkInterval` `WorkInterval.swift:5`, `cpuEligible` `Placement.swift:35`,
  and the hosted kernel's constants `Scheduling.swift:71` and `:77`.
  - **The compositions.** The linked kernel compiles `TarwinSched` and
    `TarwinBootstrap` (`tessera/build/tarwin-kernel/build-kernel.sh:104`,
    `:113`) and no source of `TarwinKernel` imports either; its README
    says "the kernel heap, the scheduler, secondary processors and
    `tessera.init` launch are not wired" (`README.md:81`, `:82`). Stage 0 runs
    one `BootstrapCPU` through `BootCPU`
    (`tessera/build/tarwin/Sources/TarwinBootstrap/BootCPU.swift`,
    called at `tessera/build/tarwin-stage0/Kernel/Entry.swift:64`). The
    hosted kernel holds a `SchedulerHeart<HostedSchedulerMachine>`
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:56`,
    `:115`), discards what `dispatch` chooses (`:226`) because the host
    dispatches its threads (HS-010), and does not build: its machine
    (`Scheduling.swift:154`) has `save`, `restore` and `enterIdle` and
    lacks `saveUserFPForKernel`, `restoreUserFPForKernel`,
    `endCPUAccounting` and `beginCPUAccounting`, which `SchedulerMachine`
    requires without defaults (`SchedulerHeart.swift:24`, `:30`, `:49`,
    `:54`; section 10 records the build failure).
  - **§12.1 and §12.3, the calls.** `Thread.setQos` and
    `Thread.setRealtime` check the job's ceiling and the entitlement
    (`tarwin-syscall/providers/Sources/TarwinCallKernel/ThreadSpace.swift:293`)
    and then reach the scheduler through `CallMachine.apply(_:toThread:of:)`
    (`CallMachine.swift:128`). `CallMachine` has no conformer outside
    tests and two probes, and both probes answer `.unsupported`
    (`libtessera/Tests/TargetProbe/Kernel.swift:227`,
    `tarwin-syscall/tests/UserTrapProbe/Kernel.swift:174`). So on no
    target does a call change a thread's class or admit a reservation.
  - **No caller** outside `tarwin-sched` for: `SchedulerSMPCoordinator`,
    `SchedulerPlacementBoard`, `SchedulerCoreTopology`, `selectWakeCPU`,
    `cpuEligible`, `balanceCluster`, `pullIntoIdleCPU` (§12.6, §12.8);
    `canAdmit`, `createDeadline`, `JobReservationLedger`,
    `DeadlineClusterLedger` (§12.3; `reclassifyDeadline` has the hosted
    kernel's one caller, with constants); `selectFrequency`,
    `selectIdleState`, `idleGovernorPlan`, `ClusterFrequencyControl`,
    `runClusterFrequencyPass`, `applyThermalThrottle`,
    `buildCPUCapacityModels`, `buildCPUFrequencyModel`,
    `buildCPUStaticEnergyModel` (§12.6 rule 1, §12.7; `tarwin-power`
    makes the firmware values these take,
    `TarwinPowerACPI/AcpiPerformanceStates.swift:113`,
    `TarwinPowerFirmware/DeviceTreeOperatingPoints.swift:80`, and nothing
    passes them on); `PreemptionAccountedMask`, `PreemptionBudgetMonitor`
    (§12.9); `SchedulerTargetMeter` (§12.11); `enterKernelFloatingPoint`,
    `leaveKernelFloatingPoint`, `LazyExtendedVectorState` (§12.10);
    `propagateWorkIntervalBoost`, `applyWorkIntervalBoosts`,
    `workIntervalFrequencyDemand` (§12.4).
  - **§12.4.** The one `WorkInterval` outside the scheduler is the
    presentation queue's (`tarwin-gpu/Sources/TarwinGPU/Presentation.swift:33`,
    `:51`), and `PresentationQueue` has no caller outside `tarwin-gpu`.
    No call creates a `WorkInterval` or declares an interval (open
    question 26).
  - **§12.2 rule 2.** Creation takes a priority and a slice and refuses
    values out of range; every caller outside tests leaves the defaults
    (0 and 3 ms), and no call sets either (open question 26).
  - **§12.2 rule 3 and §12.5.** `SchedulerHeart.propagateQoS`
    (`SchedulerHeart.swift:733`) is named by `TarwinWaitDonation` in a
    comment only; `WaitDonation`, `ActiveServiceCalls` and
    `BlockingChannelCall` have no caller outside their own packages
    (sections 15 and 16 record the same from their side).
  - **§12.10 rule 1** ("Kernel code outside `@KernelFloatingPoint` is
    compiled without floating-point registers."): not so for the linked
    kernel. Its build passes no general-registers-only option, and the
    aarch64 image built here has 26 compiled Swift functions that use
    vector registers with no bracket (section 8, the gap of 3778, has
    the evidence). **Gap.**
  - **§12.10 rule 3** ("a thread's switch mask contains only units it
    has actually used. Migration preserves that mask."): the mask is
    kept in three places that nothing joins. `LazyExtendedVectorState`
    (`tarwin-sched/Sources/TarwinSched/LazyExtendedVector.swift:15`),
    `ThreadRuntimeState.firstUse` with its own `ExtendedVectorUnit`
    (`tarwin-task/Sources/TarwinTaskCore/ThreadRuntimeState.swift:1`,
    `:60`), and the ports' trap answers and control values
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/LazyVectorControl.swift:141`,
    `ExceptionDispatch.swift:35`;
    `tarwin-arch-x64/Sources/TarwinArchX64/LazyVectorControl.swift:68`,
    `ExceptionDispatch.swift:35`). None of the three has a caller
    outside tests and probes, so no first use is trapped on a target
    and no switch reads a mask. **Gap** (composition).
    Narrowed by TS-133: the scheduler's mask is now what a machine is
    told. `SchedulerHeart` passes it to `SchedulerMachine`'s
    `saveExtendedVectors(thread:mask:)` and
    `restoreExtendedVectors(thread:mask:)` at every switch and at the
    outermost kernel floating-point bracket, and
    `extendedVectorFirstUse(_:thread:now:)` adds a unit only when the
    machine's `enableExtendedVector(_:thread:mask:)` gave it
    (`tarwin-sched/tests/TarwinSchedTests/ExtendedVectorSwitchTests.swift`
    holds the order, the migration and the bracket). What stands: the
    hosted machine still keeps a mask of its own inside its frames
    (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ThreadFrames.swift:78`),
    `ThreadRuntimeState.firstUse` is unjoined, and no linked kernel
    calls `extendedVectorFirstUse` from its trap path.
    Narrowed again by TS-134 and TS-135: `tarwin-sched/ports`
    (`TarwinSchedPorts`) is the machine side for the real units,
    `ArmLazyVectors` for SVE and SME and `X64LazyTiles` for AMX, with
    `LazyVectorMachine` wrapping a port's `SchedulerMachine`. Its order
    of copies is tested hosted against a model of each processor's
    rules, and `tarwin-sched/ports/check-embedded.sh` compiles the
    processor conformers for the kernel; they have not run on a
    processor (this machine's QEMU has no SME and its CPU no AMX). What
    stands after it: no linked kernel composes `LazyVectorMachine`, so
    no kernel gives a thread its areas or routes the trap, and the
    hosted machine's own mask is as above.
- Folded at 4111 (AC-036, the change of 4029; read, not run), §12.9:
  `sched.preemption-critical-section` has a guest case
  (`conformance/guest/Sources/GuestCases/PreemptionBound.swift`,
  `conformance/check-preemption-guest.sh`). It builds, per processor, a
  run queue and a timer queue behind kcore's interrupt-masking locks
  over `PreemptionAccountedMask` and has `PreemptionBudgetMonitor` judge
  the windows, with QEMU's instruction counter as the clock on one
  processor. This is the scheduler's and the timer queue's code on a
  target instruction set, under a composition the guest makes. **The
  gap of §12.9 stands** as the decision itself says: the bound is wall
  time "on reference devices", an emulator's instruction count is not
  that, no kernel composition installs the mask, and "the
  continuous-integration tracing checks this" has no job that runs the
  script.
- §12 in the linked kernel at 5274 (IM-026 to IM-032, the change of
  request #5675; read at 5284, the image not rebuilt to completion here:
  see Overall 1). This replaces, for the linked kernel, "no source of
  `TarwinKernel` imports either" of the 3778 re-read:
  `tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift`
  imports `TarwinSched`, `TarwinTime` and `TarwinBootstrap` and runs the
  boot processor's run queue after the memory stage (`startScheduler`,
  `:246`, called at `Bootstrap.swift:299`).
  - What runs. One `BootCPU`
    (`tessera/build/tarwin/Sources/TarwinBootstrap/BootCPU.swift:6`, the
    wrapper of `tarwin-sched`'s `BootstrapCPU` that stage 0 uses) as a
    global of the composition (`Scheduler.swift:59`, IM-027); at most
    eight kernel threads (`kernelThreadLimit`, `:35`), each on a guarded
    stack in the randomized kernel-stacks range with a machine context
    on frames of the page allocator (`createKernelThread`, `:133`); the
    thread that ran the earlier stages as thread 0, the idle thread
    (§12.1 `Idle`, "Per-CPU idle loop": `:285`, a wait-for-interrupt
    loop); `reschedule` (`:169`), which gives the queue an event, programs
    the processor's comparator with the decision's slice end and
    switches contexts.
  - **§12.9 ("The kernel is fully preemptible."), first evidence in a
    linked kernel.** The timer interrupt runs on the exception stack,
    silences the comparator and asks for thread work (`timerInterrupt`,
    `:195`); the trap exit runs `runThreadWork` (`:203`) on the
    interrupted thread's stack, which reschedules there. The probe
    variant (`TARWIN_KERNEL_PREEMPT_PROBE=1`, IM-031) has two threads
    that never yield wait for each other's progress eight times
    (`preemptionProbe`, `:316`) and publishes stage 6;
    `boot-check.sh <arch> <dir> - preempt` passes on it. The README
    claims it for aarch64 and rv64 under QEMU 10.1
    (`tessera/build/tarwin-kernel/README.md:58` to `:69`) and says QEMU's
    x64 processors are refused at trap installation (`:73`), so on x64
    the stage has run only where a host's KVM offers an accepted
    processor, which the README does not claim to have done.
  - §12.7 rule 2 ("The kernel is tickless when a CPU is idle and when it
    runs one thread."): the comparator is programmed only from the
    queue's decision and is stopped in the interrupt handler
    (`archSetTimer(nil)`, `:196`), so with the idle thread alone no
    timer is armed. Whether a lone runnable thread gets no slice end is
    `BootstrapCPU`'s decision (`sliceCounter` nil), recorded for the
    package in §17; it was not observed on the image here.
  - **Gaps that remain, all of §12 beyond one processor's queue:**
    - The queue is the single-processor bootstrap queue: the README
      says so (`README.md:92` to `:95`), `composedProcessorCount` is 1
      (`MemoryStage.swift:61`) and no secondary processor is started
      (§6.7). `SchedulerHeart`, `SchedulerSMPCoordinator`, placement,
      balancing, the capacity and energy models, the frequency and idle
      governors, reservations, work intervals and donation (§12.3 to
      §12.8) are still called by no kernel composition: the "No caller"
      list of 3778 stands.
    - Every thread is created at `SchedClass.normal` (`BootCPU.start`,
      `BootCPU.swift:17`; the probe's `.add(context:qos:)`,
      `Scheduler.swift:301`), with the default priority and slice. No
      thread of another class exists, so §12.1's precedence between
      classes, §12.2 rule 1's starvation bounds and rule 3's propagation
      are not exercised on the image; and there are no user threads.
    - §12.7 rule 2 ("The idle governor chooses CPU idle states"): the
      idle thread executes the wait instruction and nothing else
      (`archWaitForInterrupt`); §26 has the same gap from the power side.
    - §12.9's bound ("MUST NOT exceed 20 µs"): the stage masks
      interrupts around every queue operation with the architecture's
      plain mask (`archMaskInterrupts`), not `PreemptionAccountedMask`,
      so no window is measured. The gap of §12.9 above stands.
    - §12.10: contexts are switched whole by the architecture package's
      switch (`archSwitch`); no lazy vector state is involved and the
      rule 1 and rule 3 gaps of 3778 stand.
    - A thread cannot end: an entry that returns is a panic
      (`kernelThreadExit`, `Bootstrap.swift:315`), and a stack, context
      or thread slot is never freed. With eight slots and no exit this
      is bootstrap storage, not the thread lifecycle of §11.
  - Status stays Mechanism: the status word's "no linked kernel runs
    them on a target" is now false for the one-processor queue and
    preemption and true for every other rule of the section.

### §13 Virtual memory — Mechanism

- Corrected at 2524 (TW-032): §13.3 and §25.4 now state that creating a
  `Contiguous` object and setting a cache policy require `tessera.driver`
  and fail with `NotEntitled` without it. That is what
  `tarwin-mm/Sources/TarwinMM/MemoryCalls.swift:1074` and `:1776` do
  (MM-068), and what 16-libtessera.md requires of `Memory.create` and
  `Memory.setCachePolicy`.

- §13.1: address-space identifiers across `tarwin-mm` and the arch packages.
  §13.2: `tarwin-mm/Sources/TarwinMM/LargePages.swift`. §13.3:
  `MemoryObject.swift:5`. §13.6: LZ4 and zstd recompression
  (`MemoryBackingProviders.swift:3`, `Zstd.swift`). §13.7: `Swap.swift:224`.
  §13.8: purgeable state in `MemoryCalls.swift`. §13.10: `Pressure.swift:14`,
  `:93`. §13.11: `AllocatorStructure.swift:159`. §13.12:
  `SharedVirtualMemory.swift:4`. §13.13: `Footprint.swift`. §13.14:
  `KernelAddressSpace.swift:4`.
  §13.9: entropy by region `AddressSpace.swift:1583`, slide `:1511`.
  The image region these 28 bits must fit was corrected by TW-030; see
  Appendix A; `userRegion` follows it (MM-192).
- §13.5: the fault entry is `UserAddressSpace.handlePageFault`
  (`tarwin-mm/Sources/TarwinMM/PageFaultEntry.swift`, decision MM-186); it
  classifies guard, permission, tag and kernel-origin faults and returns the
  translation to publish or the exception to deliver.
  A kernel-address fault is attributed to a kernel stack's guard, shadow or
  retired extent by `KernelStackTable.diagnoseFault`
  (`tarwin-mm/Sources/TarwinMM/KernelStacks.swift`, MM-187).
- §13.2 ("use large pages transparently when a mapping is aligned and fully
  populated"): the fault entry tells the frame pool which extent a page
  belongs to and the pool places its frame so the finished extent is
  aligned and consecutive (`MemoryObject.swift` "Ordinary frame pool",
  `PageFaultEntry.swift` `largePagePlacement`, MM-188). Covered by
  `faultsIntoAFragmentedPoolStillCompleteALargePage` on all three ISAs.
- The seven Memory suite keys (`memory.cow`, `.file`, `.compression-swap`,
  `.purge-jetsam`, `.large-pages`, `.tags`, `.sva`) run on the aarch64, x64
  and rv64 QEMU machines (`conformance/check-memory-guest.sh`).
  `conformance/guest/Sources/GuestCases/Memory.swift` drives the
  memory-object space operation by operation; `MemoryFaultEntry.swift`
  drives the same keys through an address space, `handlePageFault`, the
  reclamation step and the device page-request path at each instruction
  set's page size. They call the package on the machine without address
  translation, so they are not evidence for the installed translation, the
  hardware tag fault or an IOMMU.
- aarch64 has the decoding (AA-053): `armMemoryFault`
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/MemoryFault.swift`) turns
  an abort's ESR, FAR and return address into address, access, origin and
  cause with `PageFault`'s raw values, and refuses the aborts that are not
  page faults; `tests/TarwinArchAarch64Tests/MemoryFaultTests.swift`.
  x64 and rv64 have the same since this request (AX-054, AR-063):
  `x64MemoryFault`
  (`tarwin-arch-x64/Sources/TarwinArchX64/MemoryFault.swift`) from the
  #PF error code and CR2, and `rvMemoryFault`
  (`tarwin-arch-rv64/Sources/TarwinArchRv64/MemoryFault.swift`) from
  scause, stval and the leaf the caller's walk found, which is where rv64
  learns whether the translation was missing or refused the access and
  whether a store access fault is a Zicfiss rule violation; hosted tests
  `MemoryFaultTests.swift` in each package. Neither has run on a machine.
  Gap: no trap handler calls any of the three, and then
  `handlePageFault` or the stack diagnosis in a running kernel: the linked
  kernel has no user address space and its exception dispatch halts.
- The step after the fault entry exists since this request (MM-208 to
  MM-211): `UserTranslations`
  (`tarwin-mm/Sources/TarwinMM/UserTranslations.swift`) owns an address
  space's `UserPageTable` and its record of large translations. `settle`
  takes a `PageFaultOutcome`, publishes the resolved page with the frame
  `MemoryObjectSpace.translationFrame` names, merges the extent a proof
  covers, and answers what the trap does next; `remove`, `revokeWrite` and
  `revoke(_:of:pageRange:…)` take translations away by address range or by
  object pages, the last through every mapping and every shared slice of
  the frames (`forEachFrameSharer`, `UserAddressSpace.forEachMapping(of:…)`).
  `reclaimStep` asks a `PageTranslationRevoke` before it compresses a page
  or discards a volatile object, and passes over what is refused. Hosted
  tests `tests/TarwinMMTests/UserTranslationsTests.swift`, over a plain
  format and dictionary-backed tables. Gap: no composition constructs a
  `UserTranslations` over an architecture's format and table memory, so
  the system calls' `revokeCallerTranslations` and
  `revokeWritableTranslations` and the pressure thread's reclaim step still
  reach no table, and nothing has run on a machine with translation on.
- Re-read at 2443, clause by clause. Present in `tarwin-mm/Sources/TarwinMM`:
  §13.1 widths including LPA2, LA57 and Sv57 `AddressSpace.swift:16`, `:37`;
  §13.2 every size in the table as `LargePageKind` `AddressSpace.swift:1518`,
  promotion and split `LargePages.swift` (`promote`, `splitIntersecting`);
  §13.3 the six kinds `MemoryObject.swift:5` and every listed operation
  (`read`, `write`, `pin`, `resize`, `commit` in `MemoryObject.swift`;
  `setCachePolicy`, seal and purgeable state in `MemoryCalls.swift`,
  since 2635 `tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift`);
  §13.4 rule 3 reservations `AddressSpace.swift:800`; §13.5 read-ahead
  `FaultPolicy.swift:66` (`readAheadPages`); §13.6 the two codecs chosen by
  path `FaultPolicy.swift:104`, `CompressedSegment.swift:5`, tags as part of
  the compressed frame `FaultPolicy.swift:107`; §13.7 device classes
  `Swap.swift:1` and the per-boot key `Swap.swift:74`; §13.10 bands, levels,
  victim order, `FootprintLimit` and the panic for a system-critical victim
  `Pressure.swift:15`, `:77`, `:91`, `:106`, `:248`; §13.11 modes
  `MemoryTags.swift:11` (`userTagCheckMode`),
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/MemoryTagging.swift:9`.
- §13.4 rule 1 as corrected at 2443 (TW-026): a Write and Execute request
  returns `NotEntitled` for every caller, `MemoryCalls.swift:1390`.
- §13.10 rule 2 ("The kernel signals pressure levels `Warning` and
  `Critical` to processes through LibTessera, starting with the lowest
  bands"): `MemoryPressureService.step`
  (`tarwin-mm/Sources/TarwinMM/PressureThread.swift`, decision MM-190)
  signals each change of level lowest band first through
  `MemoryPressureMachine.deliver`; LibTessera decodes the event
  (`libtessera/Sources/LibTesseraNative/SystemChannel.swift:17`, `:113`).
  **Gap:** nothing conforms to `MemoryPressureMachine` outside the tests,
  so no kernel source writes the event to a process's System channel.
- §13.7 ("written to an encrypted swap file on TRFS"): `Swap.swift` encrypts
  and tracks slots; `trfs/Sources/TRFS/SwapFile.swift` places a slot in the
  reserved extent of a TRFS file and moves its bytes (`TrfsSwapStore`,
  `trfsSwapOut`, `trfsSwapIn`; decision ST-055), tested on the host in
  `trfs/tests/TRFSTests/SwapFile.swift` and on a virtio-blk disk in a guest
  (`trfs/tests/BlockGuest`, ST-056). **Gap:** no kernel composition opens
  the swap file at boot or calls these from the reclaim path.
- Re-read at 2541, clause by clause, looking for the caller of each rule
  outside the tests and the conformance guest. Read from the sources; not
  run. Present and unchanged: §13.2 the nine sizes and the promotion
  predicate `AddressSpace.swift:1537`, `:1565`; §13.3 "`MmioRange` and
  firmware tables only" `MemoryObject.swift:1694`, `:1722`; §13.4 rule 2
  guards `MemoryCalls.swift:1417`, `:1418`; §13.7 the three device classes
  that swap `Swap.swift:13`; §13.8 "reports whether they survived"
  `MemoryCalls.swift:1758`; §13.14 code page tables read-only after boot
  `KernelAddressSpace.swift:264` (`finishBoot`).
- §13.9 and §13.4 ("Stacks 30", "Heap regions (allocator spans) 30";
  LibTessera's `Memory.map` and `Memory.reserve` take a `hint`): the
  kernel draws (TW-034, MM-191, which supersedes MM-002 and MM-057 on
  this point and agrees with LT-022). With `hint` 0 and no `Fixed`,
  `placeDynamically` (`MemoryCalls.swift:1361`) takes 64 bits from
  `MemoryCallContext.drawPlacementEntropy` (`:98`), reduces them with
  `randomSlide` to the 30 bits of the row and places at the first gap at
  or above that point of the region `2^43` to `2^46`, wrapping once to the
  start of the region and never leaving it; a nonzero `hint` is the floor
  as before. Tests: `tests/TarwinMMTests/MemoryCallTests.swift`,
  `testPlacementWithoutAnAddressFollowsTheKernelDraw`,
  `testPlacementWrapsToTheStartOfTheRegionWhenTheRestIsTaken`.
  **Gap:** the protocol's default returns no draw and the call then fails
  with `OutOfMemory` (30), so each kernel composition has to supply the
  generator. The test kernel LibTessera runs against does
  (`libtessera/Tests/LibTesseraNativeTests/MemoryKernelTests.swift`,
  `aMappingAndAReservationWithoutAnAddressArePlacedByTheKernel`: LibTessera's
  default `hint` reaches the kernel's handlers and is placed).
  `HostedMemoryCallContext`
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryObjects.swift:131`)
  does not implement `drawPlacementEntropy`, and the bare-metal kernel has
  no `MemoryCallContext` conformer; against the hosted kernel LibTessera's
  default `hint` 0 and `Thread.spawn` still fail.
  Images have their own draw (`ImagePlacementSpace`, Appendix A). The GPU
  row (24 bits) is drawn by `GpuAddressReservations.reserve`
  (`tarwin-gpu/Sources/TarwinGPU/AddressReservation.swift`, GP-048) inside
  the Appendix A.2 reservation; tests
  `tarwin-gpu/tests/TarwinGPUTests/AddressReservation.swift`, and on the
  three QEMU machines in the guest case `gpu.address-spaces`. **Gap:** no
  kernel composition or driver route calls it yet, so no address space on a
  target sits at a drawn position.
- §13.2 ("the direct map uses 32 MiB blocks, and 64 GiB blocks where
  FEAT_LPA2 is in use"): `kernelDirectMapBlockLength(.aarch64)` is 32 MiB
  and 64 GiB only with `aarch64LPA2`, and `validKernelDirectMapBlocks`
  accepts the two side by side only with it
  (`KernelAddressSpace.swift:290`, `:346`, MM-193), which agrees with the
  32 MiB level-two blocks the architecture package maps
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/UserTranslation.swift:640`,
  AA-020, AA-043). **Gap:** the linked kernel maps "the largest leaves its
  alignment allows", 16 KiB pages and 32 MiB blocks mixed
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:184`,
  `ArchAarch64.swift:9`), and does not call the validator, which has no
  caller. The architecture package programs FEAT_LPA2
  (`ArmEL2TranslationConfiguration(format: .bits52)`,
  `ArmKernelTranslation.insertDirectMap64GiB`, AA-059, run on QEMU by
  `tarwin-arch-aarch64/tests/LPA2TranslationProbe/run.sh`), but the linked
  kernel always asks for the 48-bit format, so the 64 GiB half of the row
  and the kernel range "2^52 with FEAT_LPA2" of §13.1
  (`AddressSpace.swift:39`, `kernelAddressWidth`) are installed by no
  composition.
- §13.1 aarch64: the translation control fixes both halves at 48 bits
  (T0SZ and T1SZ 16, `EL2Control.swift`, AA-020), and with the FEAT_LPA2
  format widens the kernel half alone to 52 bits (T1SZ 12, AA-059), which is what "4
  levels with the 16 KiB granule" is; the 2^47 of the table is enforced as
  the range user mappings may take (`validUserAddressWidth`
  `AddressSpace.swift:19`, `userRegion`). Consistent.
- **Gap, §13.11 ("synchronous for system processes, drivers and
  development builds, asymmetric for applications", "checks tags on kernel
  accesses to user memory through the copy routines"):** the policy exists
  twice (`MemoryTags.swift:11`; `MemoryTagging.swift:39` in
  `tarwin-arch-aarch64`, which falls back to synchronous without FEAT_MTE3)
  and the register write exists (`armMTEWriteUserTagCheckMode`,
  `MemoryTagging.swift:353`), but no source outside the tests calls the
  policy or the write, and `userCopyTagsValid` (`MemoryTags.swift:24`) is
  called only by the conformance guest: the one copy primitive in a package
  source is the hosted machine's
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/UserAccess.swift`),
  which had no tags to check.
  Since 2589 the hosted machine models tagging
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MemoryTagging.swift`,
  decision AH-032): tagged memory with per-granule tags, the synchronous
  and asymmetric user modes, `HostedUserCopy` failing a copy whose pointer
  tag differs from any granule it touches, tag save and restore in the
  packed layout, and synchronously checked kernel access (§14.3). Tested by
  `tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/MemoryTaggingTests.swift`.
  **Gap:** no source outside `tarwin-arch-hosted` uses it; tarwin-mm's tag
  policy, pagers and heap are not yet run against it.
- **Gap, §13.13 and §13.10 rule 4:** `processFootprint`
  (`AddressSpace.swift:1398`) takes the GPU and kernel-memory components as
  arguments "supplied by their respective owners" and has no caller outside
  the tests, so nothing sums a process's footprint; `enforceFootprintLimit`
  (`Pressure.swift:276`) is called only by the conformance guest. The
  per-device-class limit "set by system policy" has no source: the limit is
  a parameter.
- §13.14 ("maps its code read-execute with BTI or IBT landing pads"),
  landed at 2550 (IM-016). Every module of the linked kernel is compiled
  with the architecture's pads
  (`tessera/build/tarwin-kernel/build-kernel.sh:41` aarch64
  `-mbranch-protection=bti`, `:51` x64 `-fcf-protection=branch` with jump
  tables off, `:60` rv64 Zicfilp), and `tarwin-image-link --landing-pads
  required` refuses an image in which a relocated pointer into the code
  does not name a pad
  (`tarwin-image/Sources/TarwinImageLink/KernelImageLinker.swift:115`,
  `:371`; the trap entry and the code boundary are excepted,
  `build-kernel.sh:232`). Enforcement: aarch64 maps every executable leaf
  of the image as a guarded page (`armKernelPage` and
  `armKernelBlock32MiB` with `.code`,
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/StageOne.swift`, AA-058);
  x64 sets `IA32_S_CET.ENDBR_EN` where CPUID reports indirect-branch
  tracking (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:606`), and
  the build refuses an image with a NOTRACK branch (`build-kernel.sh:217`).
  What remains:
  - rv64 asks for its own pads but nothing checks the answer. Each hart's
    entry requests supervisor landing pads and shadow stacks through the
    SBI firmware-features extension, locked, unless firmware already
    enabled them (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S`,
    `TARWIN_RV64_ENABLE_SUPERVISOR_CFI`; decision AR-057), and
    `rv64SupervisorControlFlowIntegrity()` observes what is enforced.
    `tarwin-arch-rv64/tests/ControlFlowProbe/run.sh` executes the request,
    the observation and both kinds of violation on QEMU 10.1 (AR-059).
    Remaining: no kernel image calls the observation, so a hart whose
    firmware has neither the extension nor the bits set still runs
    without pads; and §5.1's SBI 2.0 baseline does not contain the
    extension: open question 12.
  - x64 enforcement has not run: the emulator the boot check uses does
    not have CET, and `ENDBR_EN` is skipped, not refused, on a processor
    without it although §5.1 makes indirect-branch tracking in supervisor
    mode required.
  - The link check sees code addresses stored in data. An address formed
    relative to the program counter in hand-written assembly has no
    relocation and is not checked.

- Re-read at 4824, clause by clause, caller by caller (last re-read at
  2541). Run here: `PageFaultEntryTests`, `PressureThreadTests` and
  `KernelAddressSpaceTests` of `tarwin-mm`, 27 passed; `MemoryCallTests`
  of `tarwin-mm/calls`, 54 passed. The hosted kernel
  (`tessera/build/tarwin-hosted`) targets macOS 26 and was read, not
  built. The bullets above cite the lines of the sequence they were
  written at; the memory system calls moved at 2635 to
  `tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift`, and the
  lines given here are those of 4824. Status stays Mechanism.
  - Who composes what. Three compositions use `tarwin-mm`. The W1
    bootstrap (`tessera/build/tarwin`) uses `ImageReservations` only
    (`Sources/TarwinW1Bootstrap/ImagePlacement.swift`). The linked
    kernel (`tessera/build/tarwin-kernel`) uses `KernelAddressLayout`
    and `KernelStackTable` in its memory stage
    (`Sources/TarwinKernel/MemoryStage.swift`) and nothing of user
    memory. The hosted kernel (`tessera/build/tarwin-hosted`) is the
    only source outside tests that conforms to `MemoryCallContext`
    (`Sources/TarwindKernel/MemoryObjects.swift:132`) and constructs
    `MemorySyncCalls` (`Calls.swift:542`, dispatched at `:631`).
  - §13.3, §13.4 in the hosted kernel: the calls decide over records and
    change no translation. The caller's `UserAddressSpace` is a table of
    128 mapping and 32 reservation records for aarch64 with 47 bits
    (`MemoryObjects.swift:13`; its comment: "In the hosted harness no
    guest page tables exist — the task host owns real translation").
    The task's real space, `HostedAddressSpace`, is reached by copy-in
    and copy-out (`Calls.swift:43`, `:56`; `MemoryObjects.swift:164`,
    `:176`), by thread stacks and their guards
    (`HostedThreading.swift:40`, `:50`, `:97`) and by pressure; the
    only real mappings are the loader's
    (`tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/Loader.swift:193`)
    and the stacks. **Gap:** no source applies a successful
    `Memory.map`, `protect` or `unmap` to the task's space, so §13.4's
    rules (W^X at `MemoryCalls.swift:647` and `:815`, sealed `Code` at
    `:545`) are decided and returned but a task that reads the address
    `map` returned reads nothing of the object. `Sync.wait` reads its
    word from the object's bytes through the record
    (`Calls.swift:212`), which its own comment calls "a harness
    approximation". **Gap:** `acquireFileBacking` returns nil
    (`MemoryObjects.swift:226`), so a `File` object (§13.3) cannot be
    mapped. `MemoryComposition` is built with no backing provider
    (`Kernel.swift:138`, `:145`).
  - §13.3 entitlement in the hosted kernel: `callerEntitlements`
    (`MemoryObjects.swift:153`) returns every entitlement for a task
    whose entitlement set is nil, and `tessera.driver` only for a set
    that names it; `MemoryCalls.swift:299` and `:1032` then refuse a
    `Contiguous` object and a cache policy with error 5. A process
    launched with no entitlement set carries every bit there (its
    comment: "unrestricted kernel authority (a nil set) carries every
    bit"), so for such a process §13.3's "without it either fails with
    `NotEntitled`" does not hold; which launches leave the set nil was
    not traced here.
  - §13.9: `placeDynamically` (`MemoryCalls.swift:583`) takes a nonzero
    `hint` as the lowest address and, for `hint` 0, a draw of
    `requiredRandomEntropy(.heapSpan)` above
    `ordinaryMappingRegionBase` — the clause as written. The draw comes
    from `drawPlacementEntropy` (`:96`), whose default returns nil
    (`:104`). **Gap that stands, now with its consequence:** the hosted
    context does not implement it (the only implementations are in
    tests, one at
    `libtessera/Tests/LibTesseraNativeTests/MemoryKernelTests.swift:38`),
    so in the hosted kernel a `Memory.map` without `Fixed`, or a
    `Memory.reserve`, whose `hint` is 0 fails rather than being
    "placed at the first free range at or above a position the kernel
    draws". The image, stack and heap rows of §13.9's table are the
    loader's and the hosted host's; the kernel row is drawn by the
    linked kernel (`Bootstrap.swift:181`, the stream "Tarwin 1.0
    kernel startup ranges").
  - §13.5: `handlePageFault`
    (`tarwin-mm/Sources/TarwinMM/PageFaultEntry.swift`) is named
    outside its file only by an observation site
    (`tarwin-trace/observe/Sources/TarwinObserveSites/KernelPathSites.swift`)
    and tests; `armMemoryFault`, `x64MemoryFault` and `rvMemoryFault`
    by tests only. **Gap that stands:** no trap handler of any
    composition calls them; on the hosted kernel XNU resolves the
    task's faults, and the linked kernel has no user memory.
    `compressionCodec` and `taggedFrameFaultValid`
    (`FaultPolicy.swift:103`, `:110`) are referenced nowhere, tests
    included; `readAheadPages` (`:66`) is called at
    `MemoryObject.swift:2560`.
  - §13.6, §13.7: the hosted kernel creates no compressed page and no
    swap (`tarwin-mm/hosted/README.md`: "Tarwin delegates hosted memory
    compression to XNU"; `MemoryObjects.swift`: "the hosted harness
    wires neither compression nor swap"). §13.6's "LZ4 for pages
    compressed on the reclaim path, zstd at level 1 when the background
    compactor recompresses long-unused pages", and §13.7's swap file
    under an ephemeral key, are therefore run by no composition: `backgroundCompactionStep`, `SwapLedger`,
    `BootSwapKey`, `trfsSwapOut` and `TrfsSwapStore` have no caller
    outside tests. **Gap that stands.**
  - §13.10 in the hosted kernel. `serviceMemoryPressure`
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Pressure.swift:23`)
    collects each process's band, limit and space, signals through a
    sink (`:56`), and hands the set to `HostedJetsam.handle`
    (`tarwin-mm/hosted/TarwinMMHosted/Sources/TarwinMMHosted/Pressure.swift:85`),
    which picks the victim with `selectVictim` and never picks band 6.
    Three gaps. (1) **The two sources do not agree:**
    `Pressure.swift:47` of the kernel constructs
    `HostedPressureAddressSpace(id:band:additionalFootprint:limit:space:)`
    and `:66` reads its `footprint`, and the library's type
    (`Pressure.swift:34`–`:48`) has the initializer
    `init(id:band:limit:space:)` and no `footprint` member;
    `additionalFootprint` occurs nowhere else in the repository. As
    read, `TarwindKernel` does not compile against `TarwinMMHosted` at
    4824; not built here. (2) Nothing calls `noteHostPressure` (`:10`)
    or `serviceMemoryPressure` outside
    `Tests/TarwindKernelTests/MemoryPressureTests.swift:57`, so no host
    pressure event reaches rule 2 ("to processes through LibTessera,
    starting with the lowest bands") or rule 3. (3) Rule 5's "the
    system panics with a diagnostic" is `memoryPressureMisconfigured`
    (`:94`) there, behind the same uncalled service. Rule 4 does run: after a system call
    `synchronizeFootprint` (`ProcessLifecycle.swift:237`) resizes the
    job tree's footprint and on refusal calls
    `HostedJetsam.enforceLimit` (`:258`) with the job's limit and band.
    `MemoryPressureMachine` and `MemoryPressureService`
    (`tarwin-mm/Sources/TarwinMM/PressureThread.swift:157`, `:228`),
    `enforceFootprintLimit` (`Pressure.swift:279`) and
    `criticalPressureAction` (`:311`) still have no caller outside
    tests.
  - §13.13 in the hosted kernel: the footprint is computed by the
    composition (`MemoryFootprint.swift`: `memoryObjectFootprints`
    `:29`, `exactFootprint` `:626`, `synchronizeAllFootprints` `:651`),
    adding kernel metadata of handles, threads, ports, channels,
    timers and the like to the task space's footprint. It does not
    call `processFootprint`
    (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1537`), which
    still has no caller. **Gap:** of §13.13's "its compressed memory
    at compressed size, its GPU memory" neither is a component (no
    compressed page exists there, and no GPU term is summed); page
    tables are XNU's and are not charged.
    `synchronizeAllFootprints` recomputes every family for every
    process after a system call that mutates; its cost follows the
    number of processes and objects, not the call.
  - §13.11, §13.12: unchanged. `userTagCheckMode`, `userCopyTagsValid`
    (`MemoryTags.swift:11`, `:24`) and `SharedVirtualAddressingTable`
    (`SharedVirtualMemory.swift:72`) have no caller outside tests;
    `armMTEWriteUserTagCheckMode` has none at all. The hosted copy
    routines check no tag.
  - §13.14 in the linked kernel. Present: the direct map of every
    extent of the memory map, writable and never executable
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:192`–`:207`,
    `protection: .data`); the stack, per-CPU and allocator ranges
    drawn separately (`:181`, `MemoryStage.swift`). **Gap:** "kernel
    page tables for code are made read-only after boot" has no step:
    `KernelAddressLayout.finishBoot`
    (`tarwin-mm/Sources/TarwinMM/KernelAddressSpace.swift:282`), which
    marks the table regions sealed in the layout's record, has no
    caller outside tests, and no source of `Bootstrap.swift` or the
    architecture files changes the protection of a table frame; the
    table frames lie in the direct map, which is writable.
    `validKernelDirectMapBlocks` (`:368`) and
    `kernelDirectMapBlockLength` (`:308`) still have no caller: the
    linked kernel chooses its direct-map leaves itself.
  - Outside §13 but found on the way:
    `tessera/build/tarwin-hosted/Sources/TarwindHostedSign/main.swift:52`
    names `/opt/homebrew/opt/openssl@3/bin/openssl` as the fallback
    behind the `OPENSSL` variable, which the repository's rule on
    hard-coded paths forbids ("A hard-coded fallback behind an
    environment variable is still a hard-coded path").

- Folded at 5259 (MM-202 to MM-205, the change of 5177; read, tests not
  run). `UserPageTable` (`tarwin-mm/Sources/TarwinMM/UserPageTable.swift:128`)
  is the translation tables of a user address space as an editor over
  two things it is given, a `TranslationFormat` (`:50`, the entry
  encodings; aarch64, x64 and rv64 ones are in
  `tarwin-mm/ports/Sources/TarwinMMPorts/TranslationFormat*.swift`) and
  a `TranslationTableMemory` (`:89`, table pages, loads, stores and
  invalidation): `publish` (`:336`), `remove` (`:503`), `revokeWrite`
  (`:515`), `promote` (`:689`), `splitLargePages` (`:774`) and `lookup`
  (`:823`). Edits are ordered break, invalidate, make (MM-203); a
  writable and executable leaf is refused and a large-page proof is
  verified against the entries before a merge (MM-205, §13.6, §13.8).
  **Gap:** it is a mechanism with no caller. No source outside its own
  file, the three formats and their tests names `UserPageTable`; the
  fault path of this section (`resolveFault`,
  `tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1085`) returns its
  outcome and nothing publishes it into a table, and no
  `TranslationTableMemory` exists outside the tests, so the stores are
  not yet "the composition's, which routes them through the gated
  writer of section 25.2.1" as MM-202 intends. What the entries above say of §13.2
  to §13.5 on the hosted machine's tables is unchanged.

- Folded with MM-212 to MM-214 (hosted tests and the aarch64 probe run).
  `DirectMapTableMemory`
  (`tarwin-mm/Sources/TarwinMM/DirectMapTableMemory.swift`) is a
  `TranslationTableMemory` outside the tests: table frames from a
  `TableFrameSource` (a buddy `PageArena` is one), loads and stores at
  the frame's direct-map address through a `TableEntryWriter`, and
  invalidation through a `TranslationInvalidator`, of which
  `tarwin-mm/ports/Sources/TarwinMMPorts/UserInvalidation{Aarch64,X64,Rv64}.swift`
  hold one per architecture. `tarwin-mm/ports/tests/UserTranslationsProbe/run.sh`
  boots an aarch64 image under QEMU at EL2 with translation on and runs
  a two-instruction program at EL0 in an address space made of
  `MemoryObjectSpace`, `UserAddressSpace`, `UserTranslations` over
  `Aarch64TranslationFormat` and this table memory: instruction and data
  aborts from EL0 are decoded by `armMemoryFault`, answered by
  `handlePageFault` and published; 128 touched pages merge into one
  2 MiB translation and split again when one page loses write; a
  removed page, a read-only page, a data page that is executed, an
  unmapped address, an unmapped mapping and a copy-on-write clone each
  fault as §13.2 and §13.6 say; teardown returns every table frame.
  **Gaps:** the probe is a test image, not the kernel: no source under
  `tessera/build/tarwin-kernel` constructs a `DirectMapTableMemory` or a
  `UserTranslations`, and the trap handler of the linked kernel still
  does not call `handlePageFault`. The probe's writer is
  `DirectMapEntryWriter`, a plain store; no `TableEntryWriter` over the
  gated writer of §25.2.1 exists. `X64ShootdownCarrier` and
  `RvShootdownCarrier` have no conformer outside the tests, and nothing
  has run user translations on an x64 or rv64 machine. The probe has one
  CPU, so the inner-shareable invalidation was never observed to reach
  a second one.

- Folded at 8116 (MM-217, the changes of 7913 and 8086; read, probes
  not run). §13.1 gives each process a user address space and does not
  say how a root the processor also walks for kernel addresses comes to
  hold the kernel's entries. `UserPageTable.adoptKernelHalf(memory:entry:)`
  (`tarwin-mm/Sources/TarwinMM/UserPageTable.swift:856`, forwarded by
  `UserTranslations` at `UserTranslations.swift:263`) stores the entries
  the composition supplies above the user range, once, before the root
  is installed; teardown releases the root page and the user subtrees
  only. Two bare-metal probes run `UserTranslations` under a real
  translation regime: `tarwin-mm/ports/tests/UserTranslationsProbeRv64`
  (Sv48, U-mode) and `UserTranslationsProbeX64` (four levels, ring 3,
  SMEP and SMAP on), beside the aarch64 probe that was there.
  **Gaps that stand:** `adoptKernelHalf` is called by the tests and the
  two probes only; no linked kernel builds a process's root with it
  (`tessera/build/tarwin-kernel` has no call). The two new probes are in
  no entry of the host-suite registry (section 34).

### §14 Kernel memory allocation — Partial

- §14.1: `tarwin-mm/Sources/TarwinMM/AllocatorEntries.swift:305`.
  §14.3: quarantine and retagging `AllocatorStructure.swift:22`, `:193`.
- §14.4: per-CPU caches and per-CPU page lists both take the §32 limit of
  4,096 CPUs (`AllocatorStructure.swift:36`, `BuddySet.swift`); page-list
  fallback to another CPU is indexed, not a walk of every CPU (MM-184).
- §14.4 ("the page allocator is a buddy allocator"): the memory-object
  frame pool is a buddy allocator too, with orders up to 2^18 frames
  (MM-188); `frameAllocationAndReleaseCostFollowsBuddyOrdersNotPoolSize`
  holds each allocation and release to one list operation per order.
- §14.2 ("Virtual address ranges given to a zone are never reused by another
  zone"): small zones only ever gain slabs (`HeapZone.swift` `provision`;
  no slab is returned or re-typed), and a retired large-object range is
  reused only for the same complete type id (`BuddySet.swift`
  `LargeObjectAllocator`). Covered by
  `smallZonesNeverChangeTypeAndNeverDrainOnExhaustion` and
  `perCPUBuddyReserveAndLargeGuardedAllocations`.
- §14.1, §14.5: the object table's pointer index and the job ledger cost
  the load factor however many objects and jobs have been freed (MM-185).
- Re-read at 2443. §14.1: all ten entry points exist by name
  (`AllocatorEntries.swift:331` to `:590`: `allocate`, `allocateCounted`,
  `allocateUnique`, `reallocate`, `free`, `retain`, `release`, `weakNew`,
  `weakLoad`, `weakRelease`). §14.4 contiguous reserve `BuddySet.swift:5`,
  `:297`. §14.5 charging: every live allocation carries a job charge
  (`AllocatorEntries.swift:85`).
- §14.5 ("jetsam (section 13.10) runs in its own kernel thread"): the
  thread's body is `MemoryPressureService.run`
  (`tarwin-mm/Sources/TarwinMM/PressureThread.swift`, MM-190), which
  reclaims first and terminates only at or below the critical threshold;
  tested in `tests/TarwinMMTests/PressureThreadTests.swift`. **Gap:** no
  kernel composition creates the thread or conforms to
  `MemoryPressureMachine`, so it runs in host tests only.
- **Gap, §14.1** ("The Swift kernel profile's allocation operations lower to
  these entry points"): the linked image is compiled with `-no-allocations`
  (Overall 1), so no Swift allocation in it reaches these entries yet.
- Re-read at 2501. §14.1 "`type` … never zero": a zero type identifier is
  refused (`AllocatorEntries.swift:251`). §14.3: zero fill stated at
  `AllocatorEntries.swift:330`; on MTE a tag is drawn per allocation and
  the policy is never replaced by quarantine (`HeapZone.swift:139`,
  `:443`), retag on free `AllocatorStructure.swift:197`. §14.4: above
  64 KiB (size or alignment) an allocation takes an individually guarded
  mapping (`AllocatorEntries.swift:302`). The whole surface conforms to
  kcore's `KernelAllocator` (`KernelAllocator.swift:108`,
  `kcore/Sources/KCore/Allocator.swift:37`).
- §14.5 ("`Sleepable` allocations wait for reclamation"): the wait is
  `allocate(in:machine:attempt:)` and `allocateWaitingForReclamation`
  (`tarwin-mm/Sources/TarwinMM/PressureThread.swift`, MM-190, MM-045): an
  `anyContext` allocation is one attempt, a `sleepable` one waits on the
  pressure thread through `ReclamationTickets` and is retried when memory
  was freed. `KernelHeapHandle.allocate(size:alignment:type:flags:waitingOn:)`
  (`tarwin-mm/Sources/TarwinMM/KernelHeap.swift`, MM-216) is the entry
  that does so over the heap; covered by
  `kernelHeapSleepableAllocationWaitsForReclamationAndAnyContextDoesNot`.
  **Gap:** outside tests nothing conforms to `ReclamationWaitMachine`, so
  no linked kernel sleeps in it.
- §14 as a whole, the heap a kernel starts (MM-215, MM-216):
  `KernelHeapShape` divides one extent into the allocator's tables and
  storage for 4 KiB or 16 KiB pages, `KernelHeap` is the allocator behind
  an interrupt-masking lock, and `KernelHeapHandle` is the kcore
  `KernelAllocator` over it (`KernelHeap.swift`). Destruction of a counted
  or unique object runs outside the lock, so a destructor releases what
  its object owned (`kernelHeapDestructorsReleaseWhatTheirObjectOwned`),
  and an object being destroyed cannot be retained, freed again or loaded
  through a weak reference
  (`kernelHeapObjectBeingDestroyedCannotBeRevived`). §14.3 ("freed memory
  is held in a quarantine before reuse"): `advanceQuarantine()` is the
  step, and freed memory is not served again before two of them
  (`kernelHeapHoldsFreedMemoryUntilTheQuarantineAdvancesTwice`). kcore's
  `KernelVector` grows and is destroyed through the handle
  (`kernelHeapBacksKCoreCollections`). At scale: 200,000 live objects in
  1,500 zones of a 64 MiB heap, with allocation cost flat from the first
  40,000 to the last
  (`kernelHeapScaleHundredsOfThousandsOfObjectsAcrossManyZones`; 16 to
  19 µs each in a debug build on a loaded machine), and four threads
  sharing one heap (`kernelHeapIsSharedByProcessors`). **Gaps:** the
  linked kernel (`tessera/build/tarwin-kernel`) does not construct a
  `KernelHeap` yet, nor call `advanceQuarantine` from a timer; every
  entry takes the one lock, so the per-CPU caches save zone work but not
  contention; the record tables cost about as much memory as the small
  storage they describe at the default sizing (MM-216).
  - Read against its sources at 7724 (tests not run here); it
    stands, with one finding.
    **Gap, §14.4 ("Allocations above 64 KiB take whole pages with
    guard pages on either side"):** under `KernelHeap` the guard
    pages are a bookkeeping model, not unmapped pages. `KernelHeap`'s
    initializer requires its whole extent "mapped read-write for its
    whole length" (`tarwin-mm/Sources/TarwinMM/KernelHeap.swift:161`);
    `KernelHeapShape` gives large allocations a quarter of the extent,
    "each takes its payload and a guard page on either side" (`:42`),
    and the large-object code says of them "Every non-payload byte is
    guard space in this logical model ... The architecture layer owns
    actual unmapping, while zeroing here lets validation detect any
    nonzero write" (`BuddySet.swift:669`). `KernelAllocatorEnvironment`
    (`KernelAllocator.swift:63`) has three callbacks (CPU, job,
    destructor) and none through which a page is unmapped or mapped,
    so no composition can make a guard page fault: a write past a
    large allocation lands in mapped memory and is found, if at all,
    at the next validation. This narrows "an allocation takes an
    individually guarded mapping" in the entry above to the logical
    model. The section's "the allocator traps on use-after-free"
    (quarantine and tags) is not affected.
    Since MM-218 the allocator has that callback: `LargeMappingPlatform`
    (`tarwin-mm/Sources/TarwinMM/BuddySet.swift`; `largeMapping:` of
    `KernelHeap` and `TarwinKernelAllocator`) is the composition's
    mapping of the large range, and with it only live payloads are
    reachable: the range is withdrawn at construction, a payload is
    exposed when allocated and withdrawn when freed, so guard pages,
    alignment slack and freed payloads fault at the access, and
    `advanceQuarantine` settles withdrawals on the other processors.
    Tests `tarwin-mm/tests/TarwinMMTests/LargeGuardTests.swift`: the
    reachable pages equal the live payloads through 400 random steps at
    either page size, and `kernelHeapGuardPagesAndFreedLargePayloadsFault`
    drives a `KernelHeap` with the host's page protection and takes the
    fault one byte before and after a payload and on a freed one.
    **Gap that remains:** no architecture port or linked kernel supplies
    the three functions (the linked kernel starts no heap, IM-017), so
    the fault has been taken on a host only.
    `retain`, `release` and `weakLoad` (`KernelHeap.swift:296`, `:303`,
    `:318`) take the same one lock as allocation (`locked`, `:219`),
    so every reference-count change of a heap object on any CPU is
    serialized with every allocation; MM-216 states the lock, not
    this consequence.

- At 2604 (IM-017, landed at 2604), §14.4 ("the page allocator is a buddy
  allocator with per-CPU page lists; contiguous allocations come from
  reserved regions sized at boot"): the linked
  kernel now constructs the page allocator. Its memory stage validates
  the TBIB memory map, refuses a usable entry that overlaps the image,
  the TBIB, the map or the boot set, carves the usable extents into
  arenas and assigns each to a `PerCPUBuddySet`
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:107`,
  `:213`, `:222`); the frames of the placed stacks and of the page tables
  beyond the image's pool come from it (IM-018, IM-019). **Gaps:**
  (1) every arena is assigned `use: .ordinary` (`:222`), so no region is
  reserved for contiguous allocations at boot; IM-017 defers it "until a
  composed device needs one", which the sentence does not allow for a
  kernel that is to serve DMA and large pages. (2) The set is built for
  one processor (`composedProcessorCount`, `:45`), so "per-CPU page
  lists" has one list. (3) Only the page allocator is started: the typed
  heap of §14.1 to §14.3 is not, and the image is still compiled with
  `-no-allocations`, so the §14.1 gap above stands.
  The file's header and IM-017's rationale cite "§13.2" for the page
  allocator; §13.2 is "Large pages", and the allocator is §14.4. The
  citation is in files this audit does not own.

- Re-read at 2904, caller by caller. The citations above were rechecked
  and stand (`AllocatorEntries.swift:331` to `:590`,
  `KernelAllocator.swift:108`).
  - **Gap, §14.1** ("The Swift kernel profile's allocation operations
    lower to these entry points"): nothing joins the compiler's side to
    the entries. An Embedded Swift module that allocates emits calls to
    `posix_memalign`, `free`, `swift_allocObject`, `swift_retain` and
    `swift_release`. `posix_memalign` is defined in six places in the
    tree: the boot loader's payload, which answers out of memory
    (`tarboot/soc/Runtime.swift:51`), the conformance guest
    (`conformance/guest/Sources/GuestRuntime/CRuntime.swift:89`) and four
    test or probe runtimes (`tarboot/tests/FirmwareProbe/Memory.swift:72`,
    `tarwin-hv/tests/VMXMachine/Runtime.swift:27`,
    `tarwin-update/tests/SoftRebootProbe/Common.swift:246`,
    `drivers/virtio/tests/GuestController/Heap.swift:11`). None is over
    the entries of `tarwin-mm` (how each backs its memory was not
    read).
    `TarwinKernelAllocator` is constructed by `KernelHeap`
    (`tarwin-mm/Sources/TarwinMM/KernelHeap.swift`, MM-216) and by one
    test fixture; `KernelHeap` itself is constructed only by tests so far.
    The two generic containers written against kcore's `KernelAllocator`
    (`kcore/Sources/KCore/Vector.swift`, `HashMap.swift`) are named by no
    kernel source outside kcore. So the entries still have no caller in a
    linked kernel: not the compiler's lowering, not a kernel package.
    The kernel is compiled without implicit allocations
    (`tarwin-mm/tests/check-kernel-profile.sh`), so its packages reach the
    entries by calling them through a `KernelHeapHandle`, not through a
    lowering of `swift_allocObject`.
  - **Gap, §14.1** ("`type` is the build's 64-bit type identifier of the
    allocated Swift type"): no build step produces one. No source of
    `tessera/build/tarwin-kernel` or of a build script names a type
    identifier; the values exist only as the arguments tests pass. The
    refusal of zero (`AllocatorEntries.swift:251`) is all that holds the
    clause.
  - **Gap, §14.3** ("On CPUs with MTE, the kernel heap is tagged with
    random tags, retagged on free, and checked synchronously"): in the
    mode `synchronousMTE` the heap draws a tag per slot, keeps it in the
    slab's metadata (`HeapZone.swift:415` `writeTag`) and puts it in bits
    56 to 59 of the pointer it returns (`AllocatorStructure.swift:181`
    `HeapTags.tag`, which its comment calls the "logical form of the
    hardware memory-tag operations"). Nothing in the heap stores the
    tag on the memory: the platform value it takes for tagging,
    `MemoryTagEntropy` (`HeapZone.swift:58`), draws a tag and does not
    store one. The comparison `HeapTags.check` runs when a pointer comes
    back to `free` or `reallocate` (`HeapZone.swift:487`, `:509`, `:581`;
    `BuddySet.swift:662`), so a stale pointer is caught when it is freed
    again, not when it is used. The instructions that would make the
    check a processor's exist in `tarwin-arch-aarch64`
    (`armMTEStoreTagGranule`, `armMTEZeroMemoryAndTag`,
    `armMTEWriteKernelTagCheckMode`, `armMTEWriteRandomTagState`;
    `MemoryTagging.swift:454`, `:464`, `:369`, `:393`) and no source or
    test outside that file calls any of the four. A kernel built from
    these parts on an MTE processor would hand out tagged pointers to
    untagged memory with kernel tag checking off; with it on, every such
    access would fault. The quarantine half of the sentence ("elsewhere
    freed memory is held in a quarantine") is the entry above and stands.
    Since MM-200 the heap stores the tag on the memory: `MemoryTagPlatform`
    (`tarwin-mm/Sources/TarwinMM/HeapZone.swift`, the former
    `MemoryTagEntropy`) has `store` beside `draw`, a tagged heap is refused
    without it, a slot's or large payload's first tag is stored before a
    pointer to it exists and its next one inside `free`, and no allocation
    gets the match-all tag of its untagged address
    (`HeapTags.allocationTag`, `AllocatorStructure.swift`). Tests
    `tarwin-mm/tests/TarwinMMTests/HeapMemoryTagTests.swift` decide each
    access against the stored tags. Since MM-201 `tarwin-mm/ports`
    (`TarwinMMPorts`, `Sources/TarwinMMPorts/HeapTagsAarch64.swift`) is
    that platform over the aarch64 operations: `armHeapTagPlatform()`
    draws with IRG and stores with STG, and
    `armStartKernelHeapTagging(machineWideFeatures:seed:)` seeds the
    generator and turns synchronous kernel tag checking on.
    `tarwin-mm/ports/tests/TaggedHeapProbe/run.sh` runs `HeapArena` and
    `LargeObjectAllocator` at EL2 on QEMU's virt machine with `mte=on`:
    live pointers reach their objects, and a freed pointer, a pointer
    with another tag and one object's pointer into its neighbour each
    take a synchronous tag check fault (ESR_EL2 checked); the probe fails
    when the store is removed. **Gap that remains:** the linked kernel
    (`tessera/build/tarwin-kernel`) does not start a heap at all (IM-017),
    so nothing calls these two functions outside the probe; the
    conformance guest runs with the MMU off and cannot enforce tags.
  - §14.2, §14.4, §14.5: no change. The page allocator is still the only
    part a linked kernel starts (IM-017), for one processor and with no
    contiguous reserve.

- At 6174 the section was re-read clause by clause, caller by caller
  (last re-read at 2904). Read; `check-allocator-guest.sh` was started and
  had built no image after 25 minutes queued behind other agents'
  compiles, so the on-target cases below are read, not run, this round.
  - Line numbers moved. The entries are `AllocatorEntries.swift:376`
    to `:757` (`allocate` `:376`/`:439`, `allocateCounted`
    `:391`/`:454`, `allocateUnique` `:406`/`:470`, `free`
    `:530`/`:560`, `retain` `:592`, `release` `:608`/`:645`, `weakNew`
    `:684`, `weakLoad` `:699`, `weakRelease` `:710`, `reallocate`
    `:730`/`:757`); a zero type, a zero job, a zero size or a charge
    the ledger refuses fails the allocation (`:276`);
    `TarwinKernelAllocator` is `KernelAllocator.swift:127` and its
    kcore protocol entries are `:307` to `:548`.
  - §14.1 "`type` is the build's 64-bit type identifier of the
    allocated Swift type, never zero": unchanged. No build step
    produces a type identifier; every identifier in the tree is a
    constant a test or a guest case writes.
  - §14.1, callers: unchanged. `TarwinKernelAllocator(` is constructed
    by `tarwin-mm/tests/TarwinMMTests/KernelAllocatorInterfaceTests.swift:63`
    and by nothing else; the linked kernel is compiled with
    `-no-allocations` (`tessera/build/tarwin-kernel/build-kernel.sh:104`),
    so no kernel object in it is allocated through §14 at all.
  - §14.2 "zones keyed by size class and type bucket": the complete
    type identifier is the bucket key (`HeapZone.swift:438`, `:446`),
    so two types never share a zone. Now also observed on target:
    `allocator.type-isolation`
    (`conformance/guest/Sources/GuestCases/Allocator.swift:64`) builds
    a `HeapArena` in guest memory on aarch64, x64 and rv64. This entry
    did not cite the three on-target cases (`allocator.type-isolation`,
    `allocator.zero-tag-quarantine` `:198`, `allocator.failure` `:333`,
    registered at `:413` to `:415`, run by
    `conformance/check-allocator-guest.sh`); section 34's entry did.
    They exercise `HeapArena`, the mechanism below the entries, in a
    guest image; they are not the linked kernel allocating.
  - §14.3 "On CPUs with MTE ... checked synchronously": unchanged. The
    guest case states its own limit (`Allocator.swift`, header: no QEMU
    machine of the suite enforces memory tags, so a tagged pointer is
    never dereferenced; the case is the tag platform and compares the
    tag stored on the memory with the tag in the pointer). A
    synchronous tag check fault has therefore been observed on no
    machine. `armHeapTagPlatform` and `armStartKernelHeapTagging` are
    still called by the probe only.
  - §14.4 "per-CPU page lists; contiguous allocations come from
    reserved regions sized at boot": unchanged gap in the linked
    kernel. `composedProcessorCount` is 1 (`MemoryStage.swift:61`,
    used at `:130`) and every arena is assigned `.ordinary` (`:245`);
    nothing assigns `.contiguousReserve`. "larger than 64 KiB are
    mapped individually with guard pages": `AllocatorEntries.swift:337`
    (size or alignment above 65536), observed on target by
    `allocator.failure`.
  - §14.5 "`Sleepable` allocations wait for reclamation":
    `ReclamationWaitMachine` (`PressureThread.swift:109`) still has no
    conformer outside tests, so no sleepable allocation waits anywhere
    but in a host test. "jetsam (section 13.10) runs in its own kernel
    thread": the statement above that `MemoryPressureService.run`
    "runs in host tests only" is narrowed: `MemoryPressureMachine`
    (`:157`) now has a guest conformer
    (`conformance/guest/Sources/GuestCases/MemoryFaultEntry.swift:789`,
    case `memory.purge-jetsam`) and the hosted kernel services pressure
    (section 13's entry). The linked kernel still creates no such
    thread.
  - §14.5 "Kernel memory is charged to the job on whose behalf it is
    allocated": the job comes from the environment's `currentJob`
    (`KernelAllocator.swift:101`) and a zero job fails the allocation
    (`:248` to `:249`; `AllocatorEntries.swift:276`). The specification
    does not say which job an allocation made on no job's behalf is
    charged to (an interrupt handler's, a kernel thread's, one made
    before the root job exists), and no row of `decisions.md` chooses.
    With the implementation as it is, such an allocation fails. See
    open question 39.

### §15 Synchronization — Mechanism

- §15.1: `kcore/Sources/KCore/{Locks,RwLock,SeqLock,SleepLocks,InterruptLocks}.swift`;
  lock-order cycles `LockOrder.swift:5`.
  `tarwin-sync` holds the primitives the object and call layers use:
  per-CPU epoch reader slots `tarwin-sync/Sources/TarwinSync/Epoch.swift:30`
  (SY-017), deferred reclamation `EpochReclaim.swift`, and the epoch entry of
  §9.3.4's handle lookup `TarwinSyncObjects/HandleEpoch.swift:8`.
- §15.2: `tarwin-sync/Sources/TarwinSync/WaitAddress.swift:17`.
- Re-read at 2443, no new gap in the mechanism: adaptive spinning and owner
  registration for inheritance `kcore/Sources/KCore/SleepLocks.swift:44`,
  `:55`; writer preference `RwLock.swift:33`; `WaitQueues.swift`; §15.2 the
  owner word (low 31 bits owner, bit 31 waiters) and validation after the
  shared physical page is pinned `tarwin-sync/Sources/TarwinSync/WaitAddress.swift:11`,
  `:19`.
- Re-read at 2501. **Gap, §15.1** ("Debug images build the kernel with
  lock-order validation, which records the order in which lock classes are
  taken and panics on a cycle"): two validators exist,
  `kcore/Sources/KCore/LockOrder.swift` (`KernelLockOrderContext`, a
  256-class order matrix) and `tarwin-sync/Sources/TarwinSync/LockOrder.swift:40`
  (`LockOrderValidator`), and no source outside those two files names
  either: no lock primitive in kcore or `tarwin-sync` calls a validator on
  acquisition, `build-kernel.sh` has no debug variant that would (it
  compiles `TarwinDebugImage`, the §28.3 debugger and dump, which names no
  lock order), and the
  `TARWIN-P0004` string (`tarwin-sync/Sources/TarwinSync/KernelLocks.swift:7`)
  and `PanicCause.lockOrderCycle`
  (`tarwin-panic/Sources/TarwinPanic/PanicCause.swift:184`) are raised by
  nothing. The recorded order therefore exists only in each validator's
  host tests.
  Narrowed at 2654 (SY-023 to SY-025, EX-145): under the compile condition
  `TARWIN_LOCK_ORDER` a classed `KernelSpinLock` of `tarwin-sync`
  validates before it waits and traps on a cycle
  (`tarwin-sync/Sources/TarwinSync/KernelLocks.swift:24`,
  `LockOrderDebug.swift:78` `install`), `tarwin-sync` classes its own
  state locks, and the call kernel classes seven
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/LockClasses.swift`,
  for example `CallContext.swift:19`, `TaskSpace.swift:84`).
  **Gap that stands:** the condition is set only by SwiftPM's debug
  configuration (`tarwin-sync/Package.swift:19`); `build-kernel.sh` does
  not pass `-D TARWIN_LOCK_ORDER` and no source outside tests calls
  `LockOrderDebug.install`, so no kernel image records an order;
  `KernelMutex` and `KernelRwLock` are not classed (SY-025), only their
  internal state locks; every lock of the other packages is class 0,
  which is not validated; and the kcore validator still has no caller.
- **Gap, §15.1** (`Mutex`, `RwLock`, `WaitQueue`, `Completion` as
  sleeping primitives): `KernelMutex`, `KernelCompletion` and
  `KernelWaitQueue` are generic over `KernelSleepLockBackend`
  (`kcore/Sources/KCore/SleepLocks.swift:23`, `:49`;
  `WaitQueues.swift:22`, `:107`). The only conformer outside tests is the
  hosted machine's
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SleepBackend.swift:248`);
  `tarwin-sched` supplies none, so in a linked kernel these locks cannot
  block and priority inheritance through them reaches no scheduler (see
  "Boundary protocols", row `kcore`).

- Re-read at 2904, caller by caller: each primitive of the §15.1 table
  was searched for by type name in every non-test source of
  `tessera-packages/tarwin` and of `tessera/build/tarwin-kernel`. The
  table exists twice, in kcore and in `tarwin-sync`, and the two families
  share no code.
  - `SpinLock`: `tarwin-sync`'s `KernelSpinLock` is the lock the composed
    call layers use: `TarwinCallKernel` (seven, each with a lock class,
    for example `CallContext.swift:19`, `ObjectSpace.swift:76`,
    `TaskSpace.swift:93`, `ThreadSpace.swift:51`), `TarwinIPCKernel`
    (`KernelChannelSpace.swift:13`, `:85`; `KernelPortSpace.swift:14`,
    `:82`; `KernelServiceSpace.swift:110`), `TarwinDeviceKernel`
    (`KernelDeviceSpace.swift:106`, `:107`) and `TarwinGPUKernel`
    (`KernelFenceSpace.swift:106`); the eight outside the call kernel
    have no class, so lock-order validation does not see them. kcore's
    `RawSpinLock` has one kernel user
    (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedMemoryPort.swift:40`)
    and `TicketSpinLock` none. Three packages spin on an atomic of their
    own instead: `tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift:75`
    (`FenceLock`), `tarwin-probe/Sources/TarwinProbe/Helpers.swift:73`
    (`ProbeMapLock`, which also tells a holder on its own CPU apart) and
    `tarwin-object/Sources/TarwinObject/ObjectHeader.swift:149` (the name
    lock; `tarwin-object` is below `tarwin-sync`).
  - **Gap, §15.1** ("variants that also mask interrupts"): both families
    have the variant and neither is used. `KernelSpinLock.lockInterrupts`
    (`tarwin-sync/Sources/TarwinSync/KernelLocks.swift:74`) is called by
    its own test only. kcore's `InterruptMaskingSpinLock` and
    `InterruptMaskingTicketSpinLock` (`InterruptLocks.swift:31`, `:81`)
    are constructed by tests and by the architecture probes
    (`tarwin-arch-aarch64/tests/PreemptionProbe/Probe.swift:279`,
    `tarwin-arch-x64/tests/PreemptionProbe/Probe.swift:308`,
    `tarwin-arch-rv64/tests/IPIProbe/Probe.swift:233`), where they run on
    QEMU over the ports' masks (`ArmGICOrdinaryInterruptMask`,
    `X64InterruptFlagMask`, `Rv64InterruptEnableMask`). No kernel source
    takes a lock with interrupts masked; the call layers reach the same
    end through their machine's `critical` (`CallMachine.critical`,
    `tarwin-syscall/providers/Sources/TarwinCallKernel/CallMachine.swift`),
    which has no conformer outside tests and probes.
  - **Gap, §15.1** (`Mutex`, `RwLock`, `SeqLock`, `WaitQueue`,
    `Completion`): no source outside the defining package names
    `KernelMutex`, `KernelRwLock`, `KernelSeqLock`, `KernelWaitQueue` or
    `KernelCompletion` of either family. `tarwin-sync`'s mutex and
    reader-writer lock do not block by themselves: `lock` returns
    `.queued` with a ticket and the donation to apply
    (`Mutex.swift:43`, `:180`), and the caller is to sleep and to give
    the donation to the scheduler; with no caller, adaptive spinning,
    writer preference and priority inheritance through kernel locks are
    exercised by each family's own tests and nowhere else. This is wider
    than the backend gap above: there is neither a backend nor a use.
    The scheduler has the receiving side: `WaitPropagationChannel.mutex`
    (`tarwin-sched/Sources/TarwinSched/WaitPropagation.swift:3`), also
    reached only by tests and the conformance guest.
  - `Epoch`: in use. The call kernel, `TarwinIPCKernel`,
    `TarwinDeviceKernel` and `TarwinGPUKernel` read handles and objects
    inside `EpochDomain.withRead` with the calling CPU's slot (for
    example `CallContext.swift:176`, `KernelChannelSpace.swift:464`,
    `KernelDeviceSpace.swift:467`, `KernelFenceContext.swift:54`) and
    retire storage through one `EpochReclaimer`
    (`ObjectSpace.swift:63`, `:355`). "Writers free memory after every
    CPU has left the epochs that could see it" holds
    (`Epoch.swift:91` `finishGracePeriod`). Grace periods are driven
    only on demand: `KernelObjectSpace.reclaim` runs when a pool is
    empty (`ObjectSpace.swift:365` `afterReaders`, at most four passes of
    eight) and the other spaces' `reclaim` at their own creation and
    close paths; the comment's "timer tick or an idle CPU"
    (`ObjectSpace.swift:376`) has no caller, so retired storage waits
    until the next creation that finds its pool empty. Not a gap of the
    section, which sets no time. kcore's `KernelEpochDomain`
    (`kcore/Sources/KCore/Epoch.swift`) has no user.
    `HandleReadView.pin(_:kind:need:in:slot:)`
    (`TarwinSyncObjects/HandleEpoch.swift:9`) has no caller either; the
    spaces enter the domain themselves.
  - `tarwin-sync` also carries a `TranslationShootdown`
    (`tarwin-sync/Sources/TarwinSync/TranslationShootdown.swift`) that
    nothing imports; `tarwin-mm` has its own type of the same name
    (`tarwin-mm/Sources/TarwinMM/TranslationShootdown.swift`).
  - Lock-order validation: unchanged since 2654. `TARWIN_LOCK_ORDER` is
    defined by `tarwin-sync/Package.swift:19` for SwiftPM's debug
    configuration and by `tarwin-sync/check-embedded.sh:45`;
    `build-kernel.sh` does not pass it and `LockOrderDebug.install` is
    called by two test files only.
  - §15.2 ("queue waiters on a hash of the physical page and offset"):
    `WaitAddress` is a frame and an offset, and its hash mixes both
    (`WaitAddress.swift:1`, `:35`); the table is `AddressQueue`, one
    lock per bucket, two buckets nested only by `requeue` in index order
    (`AddressQueue.swift:121`, `:398`). The calls are
    `tarwin-syscall/providers/Sources/TarwinSyncCalls/WaitCalls.swift`:
    the page is pinned and named by its physical address before the
    queue is entered (`withReadable`, `:19`, `:136`), the word is loaded once
    under the bucket lock, and a wake takes only the address, so a
    64-bit waiter is woken through the same key.
  - §15.2 ("the waiter's scheduling context is propagated to the
    owner"): a 32-bit wait resolves the owner bits of the expected word
    to a live thread (`WaitCalls.swift:141`, `liveOwner32`) and the
    queue reports `.block(ticket, key:, owner:)`, `.move(...,
    oldOwner:, newOwner:)` and `.ready` to the context
    (`AddressQueue.swift:77`), which hands them to
    `CallMachine.schedule` ("mark it blocked ..., moved or ready, and
    apply priority donation"). The donation is
    `tarwin-syscall/wait-donation/Sources/TarwinWaitDonation/WaitDonation.swift`
    (EX-150): `WaitDonation.apply(_:thread:scheduler:)` turns each
    change into an edge of the scheduler's one `WaitPropagation` graph
    (`.block` begins it, `.ready` ends it, `.move` ends the edge to the
    owner of the word left and begins one to the owner the target
    names) and gives every thread whose inherited class changed, down
    the chain of owners that themselves wait, to
    `DonationScheduler.lend` (`SchedulerHeart.propagateQoS`). What is
    lent is the class: §12.5's scheduling context is more ("class,
    relative priority, deadline parameters, budget accounting"), the
    scheduler's graph carries classes only, and a deadline waiter lends
    the interactive class rather than its reservation.
    `WaitDonationTests` runs it over the real `AddressQueue` and a
    `SchedulerHeart` (wake, timeout, cancellation, requeue, chains
    across wait kinds, cycles, a reclassified waiter, an owner that is
    gone); `WaitDonationBenchmarks` holds a wait and wake, and a class
    change, flat beside 200,000 standing waits;
    `tarwin-syscall/tests/check-kernel-profile.sh` compiles the module
    for the three ISAs without allocation. **Gap:** nothing calls it.
    `CallMachine` has four conformers, all tests or probes, none of
    which holds a `WaitDonation`; the two that run on QEMU answer
    `liveOwner32` with zero
    (`tarwin-syscall/tests/UserTrapProbe/Kernel.swift:143`), so no wait
    on a target has ever had an owner. **Open:** the owner of a wait is
    fixed when it is queued. After the owner's `Sync.wake` wakes one
    waiter, the waiters left on the word keep lending to the thread
    that released it until they are woken, requeued or time out;
    §15.2 does not say who they lend to once the word names a new
    owner, and no code re-reads the word.
  - `Sync.requeue` (LibTessera section 7.4, call 105) is implemented in
    the same provider: a moved 32-bit waiter takes the owner the target
    word names, sampled once with both bucket locks held, and a 64-bit
    waiter takes none (`AddressQueue.swift:437` to `:447`). §15.2 named
    three calls and no rule for a moved waiter; TW-039 states the rule
    the code follows (see Corrections).
- The entry the change of 3115 wrote above (§15.2, `TarwinWaitDonation`,
  EX-150) was read against its source at 3525 and stands as written,
  its gap included: `WaitDonation` is named by no source outside
  `tarwin-syscall/wait-donation` and its tests, the module is not in
  the kernel's module list (`tessera/build/tarwin-kernel/build-kernel.sh:96`),
  and no `CallMachine` holds one. What it lends is the class
  (`DonationScheduler.lend`, `WaitDonation.swift:12`), which the entry
  states against §12.5's "class, relative priority, deadline
  parameters, budget accounting". Its "Open" (who the waiters left on a
  word lend to once the word names a new owner) is a question about
  §15.2's text; it is listed as open question 24.

- At 6174 the section was re-read clause by clause, caller by caller
  (last re-read at 2904). Read; `tarwin-sync`'s `LockOrder`,
  `KernelLockTests` and `SpinLockTests` run, 37 passed.
  - §15.1, table row "Spin lock ... interrupts disabled where the lock
    is taken from interrupt context": the statement above that kcore's
    interrupt-masking locks are constructed by tests and the
    architecture probes is widened.
    `InterruptMaskingTicketSpinLock` now runs on target in the
    conformance guest
    (`conformance/guest/Sources/GuestCases/PreemptionBound.swift:114`,
    `:367`), and `RawSpinLock` is used by
    `kcore/Sources/KCore/ContextIDGenerations.swift:75` and by the
    guest (`LimitEngine.swift:113`, `CRuntime.swift:87`).
    `tarwin-sync`'s own `KernelSpinLock.lockInterrupts`
    (`KernelLocks.swift:74`) still has no caller outside its tests.
  - §15.1, rows "Mutex", "Reader-writer lock", "Sequence lock", "Wait
    queue / completion": unchanged. `KernelMutex` (`Mutex.swift:66`),
    `KernelRwLock` (`RwLock.swift:115`), `KernelSeqLock`
    (`SeqLock.swift:6`), `KernelWaitQueue` (`WaitQueue.swift:36`) and
    `KernelCompletion` (`:200`) are named by no source outside
    `tarwin-sync`, its tests and the hosted kernel's
    `KernelSupportTests`. No kernel thread blocks on any of them.
  - §15.1, row "Epoch reclamation": unchanged; kcore's
    `KernelEpochDomain` has no user.
  - §15.1 "Debug images build the kernel with lock-order validation":
    unchanged gap. `tarwin-sync/Package.swift:19` defines
    `TARWIN_LOCK_ORDER` for a debug build of the package;
    `build-kernel.sh` defines only `TARWIN_KERNEL_FAULT_PROBE` (`:88`)
    and `TARWIN_KERNEL_PREEMPT_PROBE` (`:95`), so no kernel image is
    built with validation. `LockOrderDebug.install` and
    `KernelLockOrderContext` have no caller outside tests.
  - §15.2, wait on address: the conformance guest builds an
    `AddressQueue` (`Syscalls.swift:107` to `:115`) and a
    `WaitPropagation` (`Scheduling.swift:526` to `:543`). The provider
    asks the context for the owner (`liveOwner32`,
    `tarwin-syscall/providers/Sources/TarwinSyncCalls/WaitCalls.swift:32`,
    used at `:141`).
  - §15.2, the hosted kernel
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift`,
    read, not built this round): `withReadable` (`:212`) keys a wait by
    the virtual address's page for a process span, or by the object's
    slot and page for object-backed memory, where §15.2 keys the queue
    by the physical page; the file's own comment calls the aliasing of
    shared slices under their own object identity a harness
    approximation. Two mappings of one page in two processes therefore
    do not meet on one queue there. `owner(of:ifEqualTo:)` answers 0
    (`:246`), so the hosted kernel lends no priority to a lock owner
    ("a waiter ... lends its scheduling parameters to the owner"), and
    it has no `liveOwner32`, the requirement `WaitQueueContext` now
    has, which agrees with section 10's entry that this composition no
    longer compiles.
  - §15.2, donation: the statement above that `WaitDonation` is named
    by no source outside `tarwin-syscall/wait-donation` and its tests
    is corrected: `tarwin-gpu/gpu-donation`
    (`Sources/TarwinGPUDonation/FenceDonation.swift:283`, `:311`,
    `:513`; GP-053, section 22's entry) lends through it for GPU
    fences. It is still in no kernel module list
    (`build-kernel.sh:111` onward) and no `CallMachine` holds one, so
    a thread blocked in `Thread.wait` on a priority-inheritance word
    in the linked kernel lends nothing.

### §16 Inter-process communication — Mechanism

- §16.1: queue limit `tarwin-ipc/Sources/TarwinIPCChannels/ChannelQueue.swift:46`;
  copy-on-write transfer from 16 KiB `ChannelTransfers.swift:51`.
- §16.2: `tarwin-object/Sources/TarwinObject/EventEndpoints.swift`.
- §16.3: `tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift:9`.
  A thread blocked on a port raises the threads working on that port's
  asynchronous calls to its class (§12.2 rule 3) through
  `tarwin-ipc/Sources/TarwinIPCChannels/PortCompletionWaits.swift` (IP-051).
- §16.4: 128 bytes and 4 handles in registers `DirectServiceCall.swift:19`.
  A request queued from a CPU other than the parked server's wakes it through
  `tarwin-ipc/Sources/TarwinIPCChannels/ServiceParking.swift` (IP-049).
  A queued blocking call raises the server that received it to the caller's
  class (§12.2 rule 3) through
  `tarwin-ipc/Sources/TarwinIPCChannels/QueuedServiceWaits.swift` (IP-050).
  §16.4.4 round trip: `tarwin-ipc/tests/TarwinIPCTests/DirectSwitchBenchmarkTests.swift`
  times it on the host through the production scheduler boundary and, apart
  from that, the IPC state machine alone (IP-052). Gap: no measurement on a
  reference device. The conformance guest's `ipc.call` case
  (`conformance/guest/Sources/GuestCases/SynchronousIPC.swift`) runs the
  direct switch, the donation and both size boundaries on QEMU machines.
  The asynchronous `Channel.call` system call is
  `tarwin-ipc/Sources/TarwinIPCObservers/AsyncChannelCalls.swift`, over the
  submission path ring records use (IP-054). The blocking form of the same
  call is `tarwin-ipc/Sources/TarwinIPCObservers/BlockingChannelCalls.swift`
  (a zero port word selects it; `ChannelCalls` registers both forms), over
  `tarwin-ipc/Sources/TarwinIPCChannels/BlockingChannelCall.swift`, which
  composes `ActiveServiceCalls.submitTracked`, `QueuedServiceWaits` and the
  reply's two ways back (IP-056). The native kernel's state for this path is
  `KernelServiceSpace` (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceSpace.swift`,
  IP-061 to IP-064): bindings made on the first receive or call, receive,
  call start, reply, deadlines, thread exit, and the teardown of a closed
  end across CPUs, over the production `BootstrapCPU`
  (`kernel/Tests/TarwinIPCKernelTests/ServiceSpaceTests.swift`). The kernel
  context of the three calls is `KernelServiceContext`
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift`,
  IP-065 to IP-069): it conforms to `BlockingChannelCallCaller`,
  `ServiceReceiveContext` and `ServiceReplyContext`, and to the contexts of
  the channel and handle providers so that a close by any call tears down
  the bound services. A system call holds only its own process's handle
  table (process locks are one class,
  `tarwin-syscall/providers/Sources/TarwinCallKernel/LockClasses.swift:10`),
  so a message without handles switches directly and a message with
  handles takes the channel path (IP-065; superseded at 8221 by IP-080,
  see "Folded at 8240" at the end of this section: up to four handles
  now travel with the direct switch).
  `kernel/Tests/TarwinIPCKernelTests/ServiceContextTests.swift` runs the
  providers over it on the production `BootstrapCPU`: direct round trip on
  the caller's context, queued call with class inheritance, handles, large
  messages, a call inside one process, a receiver on another CPU, both
  closes and both deadlines; `ServiceContextBenchmarkTests.swift` measures
  the round trip with 16 and 8,192 other services bound. Gap: nothing in
  the kernel image implements `ServiceCallMachine` (IP-067: the context
  switch, the service notification interrupt, the timer's `expire`) or
  registers these providers, so the calls still do not run in a booted
  kernel, and the 0.6 µs figure of rule 4 is unmeasured on reference
  devices. LibTessera's wrapper is the `channelCall` overload
  without a port and `channelRequest` on top of it
  (`libtessera/Sources/LibTesseraNative/Channels.swift`, LT-021), run
  against `BlockingChannelCalls` in
  `libtessera/Tests/LibTesseraNativeTests/BlockingCallTests.swift`.
- §16.5: `tarwin-ipc/Sources/TarwinIPC/ChannelCallTable.swift:32`; the
  guest's `ipc.cancel` and `ipc.peer-death` cases run it on QEMU machines.
  Since 2525 `tarwin-ipc/tests/TarwinIPCTests/ChannelCallTableModelTests.swift`
  runs random histories of replies, deadlines, cancellations and closes
  against a direct statement of "ends exactly once" (host evidence).
- Re-read clause by clause at 2557. Present: §16.1 the 64 KiB and
  64-handle limits (`tarwin-ipc/Sources/TarwinIPC/ServiceCall.swift:106`,
  64 grant slots a message `ChannelQueue.swift:69`), `ShouldWait` on a full
  queue (`ChannelQueue.swift:136`), `WRITABLE` in the end's signal word
  (`ChannelPair.swift:372`); §16.2 `PEER_CLOSED` on the surviving end of an
  event pair (`tarwin-object/Sources/TarwinObject/EventEndpoints.swift:176`);
  §16.4 rule 2: the scheduler side of the direct switch is `BootstrapCPU`
  of `tarwin-sched`
  (`tarwin-ipc/Sources/TarwinIPCChannels/SchedulerBridge.swift:9`).
- **Gap, §16.1 ("for messages of 16 KiB or more whose buffers are
  page-aligned, transfers the pages copy-on-write"):** the queue side is
  there (`channelCopyOnWriteEligible` `ChannelTransfers.swift:50`,
  `ChannelPair.sendCopyOnWrite` `ChannelPair.swift:244`), and it captures
  and releases pages through `ChannelPageTransfers`
  (`ChannelTransfers.swift:21`). Every conformer in the sources refuses:
  `NoChannelPageTransfers` (`ChannelQueue.swift:7`),
  `NoServicePageTransfers` (`ServiceQueued.swift:7`) and
  `ChannelWriteNoPageTransfers`
  (`tarwin-syscall/channel-calls/Sources/TarwinChannelCalls/Write.swift:23`,
  whose comment says it "is not a conforming production transfer owner").
  `tarwin-mm` has no capture of a user range for a channel. So every
  message is copied; the conformers that capture are in tests.
  Narrowed at 2656 (MM-196, MM-197): `tarwin-mm/calls` has the capture
  (`Sources/TarwinMMCalls/MessageCapture.swift`, `MemoryMessageCaptures`;
  a copy-on-write slice where the message lies in one readable mapping of
  an anonymous object, a copy otherwise) and a `ChannelPageTransfers`
  conformer over it
  (`Sources/TarwinMMChannelTransfers/MemoryChannelTransfers.swift`), and a
  snapshot is taken only after `revokeWritableTranslations`
  (`MemoryCalls.swift:89`, called at `:377`, `:708` and
  `MessageCapture.swift:68`). **Gap that stands:** no source outside
  `tarwin-mm/calls` and its tests names `MemoryChannelTransfers` or
  `MemoryMessageCaptures`; the only transfer owner a source hands the
  channel write call is `ChannelWriteNoPageTransfers`
  (`tarwin-syscall/tests/ExecutionProbe/Probe.swift:188`), so every
  message is still copied. The
  only conformer of `revokeWritableTranslations` outside tests is the
  protocol's default, which revokes nothing.
- **Gap, §16.1 ("default 1,024 messages"):** `ChannelQueue.defaultMessages`
  (`ChannelQueue.swift:45`) is read by the conformance guest and by tests
  only. The queue's depth is whatever storage its creator passes, and the
  one creator outside tests and the guest is the hosted kernel, with 8
  messages and 64 KiB a direction
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:150`). No
  kernel composition creates a channel (`ChannelCreateContext`, §10).
- At 2593 (IP-057, landed at 2582): `tarwin-ipc/kernel` holds the native
  kernel's channel objects, a fixed pool in storage its creator supplies
  (`Sources/TarwinIPCKernel/KernelChannelSpace.swift`), joined to the
  call context by `KernelChannelContext` (`KernelChannelContext.swift:34`).
  The two gaps above stand as written: the pool's queue depth is still a
  parameter of its creator (`KernelChannelSpace.swift:135`, any count up
  to `ChannelQueue.maxMessages`), the context is generic over the page
  transfers, and both are constructed only in the package's tests, there
  with `ChannelWriteNoPageTransfers`
  (`kernel/Tests/TarwinIPCKernelTests/ChannelSpaceTests.swift:16`).
  Appendix A.4: indices wrap as TW-033 defines (IP-059, which withdraws
  IP-044; see §37).
- At 2642 (IP-058, landed at 2597; lines of 2642), §16.3: `tarwin-ipc/kernel` now also
  holds the native kernel's completion ports, a fixed pool in storage its
  creator supplies (`Sources/TarwinIPCKernel/KernelPortSpace.swift:69`),
  joined to the port call providers by `KernelPortContext`
  (`KernelPortContext.swift:135`).
  - "Any thread may wait on a port; waiting threads form a work pool,
    woken one per completion": a sleeper in `Port.wait` is queued under
    the port's koid (`KernelPortWaiter`, `KernelPortContext.swift:399`),
    each completion wakes exactly one (`wakeOne`, `:109`), and a
    woken thread that takes nothing passes its wake on (`passWake`,
    `:447`, called from
    `tarwin-ipc/Sources/TarwinIPCObservers/PortWaitCalls.swift`).
    Tests: `testEachCompletionWakesOneSleeper`,
    `testASleepingWaitReturnsThePostedCompletion`,
    `testThreadsShareAPortConcurrently`
    (`kernel/Tests/TarwinIPCKernelTests/PortSpaceTests.swift:178`, `:160`,
    `:282`); the cost per port does not grow with the number open
    (`PortSpaceBenchmarkTests.swift:63`).
  - "optionally with rings (section 10.5)": at 2604 the context had no
    `createRingPort` and a ring-backed port answered `Unsupported`
    (IP-058). Closed at 2631 (IP-060): `KernelPortContext.createRingPort`
    (`KernelPortContext.swift:255`); see §10.5 for what remains.
  - **Gap (composition):** the port space, context and waiter are
    constructed only in the package's tests
    (`kernel/Tests/TarwinIPCKernelTests/Host.swift`); nothing under
    `tessera/build/tarwin-kernel` names them, so no kernel has a port.
  - `KernelPortContext.swift:392`'s comment and IP-058's rationale cite
    "§16.2" for ports; §16.2 is "Events" and ports are §16.3. The
    citation is in files this audit does not own.
- Folded at 3525 (IP-070 with the revised IP-063, the change of 3064;
  read, tests not run). §16.1 with §32 ("CPUs | 4,096"): the directory
  of parked receivers and of donated calls
  (`tarwin-ipc/Sources/TarwinIPCChannels/ServiceParking.swift`) and the
  per-CPU registry (`ServiceWaiters.swift`) keep one leader a service
  with its other CPUs and receivers on peer links, and a teardown is
  passed from one holding CPU to the next
  (`ServiceParking.holder(service:except:)`, `:116`) instead of being
  addressed by a 64-bit mask of CPUs. `KernelServiceSpace`
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceSpace.swift:137`)
  now takes any count of CPUs its storage is sized for, so the
  synchronous call path no longer stops at 64 CPUs, and a service
  served on many CPUs no longer lengthens the bucket chain its
  neighbours search. The composition gap above stands: the service
  space is constructed only in the package's tests.

- Re-read clause by clause, caller by caller, at 4400 (last at 2557).
  The citations above moved: the queue's default and largest depth are
  `ChannelQueue.swift:45` and `:46`, `ShouldWait` `:137` and `:206`,
  `WRITABLE` in the end's signal word `ChannelPair.swift:395`,
  `sendCopyOnWrite` `:267`, the 16 KiB threshold
  `ChannelTransfers.swift:53`. The mechanisms are as recorded. What the
  re-read adds is who runs them.
  - **Gap (composition), all of §16:** the linked kernel
    (`tessera/build/tarwin-kernel`) compiles `TarwinIPC`,
    `TarwinIPCChannels`, `TarwinChannelCalls` and `TarwinIPCObservers`
    (`build-kernel.sh:121` to `:124`) and no file under its `Sources`
    imports one of them. `tarwin-ipc/kernel` (`TarwinIPCKernel`: the
    channel, port, service and timer spaces and their contexts) and
    `tarwin-syscall/providers/Sources/TarwinCallKernel` (the kernel
    call context they are built on) are not in the build's module list
    at all. No source outside the tests constructs a
    `KernelChannelSpace`, `KernelPortSpace`, `KernelServiceSpace` or
    `KernelTimerSpace`, and no source outside the tests conforms to
    `PortCallMachine` (`kernel/Sources/TarwinIPCKernel/KernelPortContext.swift:31`),
    `ServiceCallMachine` (`KernelServiceContext.swift:36`) or
    `TimerCallMachine` (`KernelTimerContext.swift:10`). With §10's
    finding of 4254 (the exception dispatch panics on a system call) no
    booted kernel has a channel, an event, a port or a service. The one
    kernel that runs any of §16 is the hosted one, and the conformance
    guest runs the portable state machines on QEMU machines without a
    system call.
  - §16.1 ("moves the handles, with their rights, out of the sender's
    table"): `moveForChannel`, called from the queue's send and from the
    direct path (`DirectServiceCall.swift:40`). Present.
  - §16.1 ("default 1,024 messages"): unchanged. The hosted kernel still
    gives a direction 8 messages and 64 KiB of bytes
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:150`
    to `:154`), so one message of the largest size the same sentence
    allows fills a direction; `KernelChannelSpace` takes the depth from
    its creator (`KernelChannelSpace.swift:124`, `:135`), and
    `defaultMessages` is read only by
    `conformance/guest/Sources/GuestCases/Limits.swift:269`.
  - §16.1 (copy-on-write from 16 KiB): unchanged since 2656. Every
    transfer owner a source hands a channel refuses
    (`NoChannelPageTransfers`, `ChannelQueue.swift:7`, used at `:262`
    and `:374`; `NoServicePageTransfers`, `ServiceQueued.swift:7`, used
    at `:83` and `BlockingChannelCall.swift:234`;
    `ChannelWriteNoPageTransfers`,
    `tarwin-syscall/channel-calls/Sources/TarwinChannelCalls/Write.swift:23`),
    and nothing outside `tarwin-mm/calls` names
    `MemoryChannelTransfers`. A request or a reply of a synchronous call
    that takes the channel path is therefore always copied, whatever its
    size and alignment.
  - §16.2: `Event.create` and `EventPair.create` are `EventCalls`
    (`tarwin-syscall/providers/Sources/TarwinObjectCalls/EventCalls.swift:22`)
    over `EventNamespace`, which the kernel call context
    (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift:257`)
    and the hosted kernel (`Calls.swift:25`) implement; `PEER_CLOSED` on
    the survivor is `EventEndpoints.swift:176`, from `closeEnd` (`:162`).
    Present as mechanism; the composition gap above applies.
  - §16.4 rule 1 ("A `Service` object is bound to the server end of a
    channel"): no call creates or binds a Service and no handle names
    one. `Service.receive` and `Service.reply` take the channel handle
    (`libtessera/Sources/LibTesseraNative/Channels.swift:161`, `:181`);
    the kernel makes an object of type 28 itself, with no rights, at the
    first receive or the first blocking call on an end
    (`tarwin-ipc/Sources/TarwinIPCChannels/ServiceBindings.swift:135`,
    IP-062). §9.2's row "28 | `Service` | The server side of synchronous
    calls on a channel" is then an object no process can hold, wait on
    or close. The specification says a Service "is bound" without a
    call that binds it, so this is recorded as a choice (IP-062) and
    not as a gap; open question 28.
  - §16.4 rule 3 ("travel in registers and a per-thread message area,
    with no copy through kernel buffers"): the portable direct path
    writes from the sender's buffer into a `ServiceArea` its caller
    names (`DirectServiceCall.swift:28`). In the native kernel that
    area is kernel memory: `KernelServiceAreas`
    (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:90`),
    128 bytes and four names a thread slot, written while the
    destination thread is switched out and copied to its user buffer
    when it runs again (IP-068, "a switch never writes through the
    memory of a process that is not the one running", `:85` to `:89`).
    A direct message is therefore copied twice, once into kernel memory
    and once out, where the clause has none through kernel buffers; the
    calls take the addresses of user buffers
    (`libtessera/Sources/LibTesseraNative/Channels.swift:120` to `:126`)
    and carry no message bytes in registers. **Gap** against the clause as
    written; whether the area is user memory the kernel maps for the
    purpose, and how a thread names it, the specification does not say
    (open question 28).
  - §16.4 rule 4: no measurement on a reference device, as before; the
    host figures are `DirectSwitchBenchmarkTests` and
    `ServiceContextBenchmarkTests`.
  - **Gap, §16.4 rule 5 ("LibTessera's RIDL channel transport chooses
    it automatically for request–reply calls"):** the transport is
    `channelRequest`
    (`libtessera/Sources/LibTesseraNative/Channels.swift:133`: one
    blocking `Channel.call`, the reply checked against the request's
    ordinal and transaction). It has no caller outside
    `libtessera/Tests/LibTesseraNativeTests/BlockingCallTests.swift`,
    and no package under `tessera-packages/` generates a RIDL client, so
    nothing chooses it.
  - §16.5: the call table (`tarwin-ipc/Sources/TarwinIPC/ChannelCallTable.swift`:
    `expire` `:22`, `reply` `:35`, `takePeerClosed` `:310`) and, in the
    native kernel, `KernelServiceSpace.endpointClosed` passed as the
    `closed:` callback of every closing call (IP-066). The deadline of
    a blocked caller is `ServiceCallMachine.onCPU(deadline:)`, which no
    machine implements (above).

- §10.5 rule 2 with §9.6 and §17.2 at 4942 (IP-074, folded at 4943;
  read, tests not run). Of what the 4111 entry of section 9 quotes the
  package's README as not done ("signal waits submitted through a
  port's ring, cancellation when the name an observer was armed through
  is closed, and timer objects"), the first is done and the third was
  IP-073: `KernelRingSignals`
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingObjects.swift:28`,
  `waitSignal` `:44`) and `KernelRingTimers` (`:121`, `setTimer`
  `:141`) are the two halves of a machine's `PortRingBackend`
  (`tarwin-ipc/Sources/TarwinIPCObservers/RingExecution.swift:91`). A
  wait or a timer armed through the ring is an observer of
  `KernelObserverSpace` or an arming of `KernelTimerSpace` like one a
  system call arms and completes on the ring's own port (IP-013). A
  turn holds the handle table and the port, which are ordered after an
  observer list and a timer shard, so it takes those without waiting;
  when it cannot, the backend answers `busy`, the record stays in the
  submission ring and the port gets another turn. Unstated by §10.5
  and decided by IP-074: that order, and that a timer armed on another
  port is withdrawn and completed as Cancelled by the next `settle`
  before the turn after arms it. Tests
  `kernel/Tests/TarwinIPCKernelTests/RingObjectTests.swift`; benchmark
  `RingObjectBenchmarkTests.swift` (16 against 16,384 other observed
  objects and armed timers). **Gaps that stand:** no source outside
  the package and its tests names `KernelRingSignals` or
  `KernelRingTimers`, and no source outside the tests conforms to
  `PortCallMachine`, whose `RingBackend`
  (`KernelPortContext.swift:35`) would be built from them; the
  composition gap of the 4400 re-read above is unchanged
  (`TarwinIPCKernel` is not in the linked kernel's module list).
  Cancellation when the name an observer was armed through closes is
  still listed as not covered (IP-072).

- §10.5 rule 2 with §16.1 at 5955 (IP-076, landed at 5905; read,
  `TarwinIPCKernelTests.RingChannelTests` and
  `RingChannelBenchmarkTests` run in `tarwin-ipc/kernel`, 10 tests
  passed). "LibTessera writes operations (I/O, timers, waits, channel
  operations) to the submission ring. The kernel consumes them when a
  thread calls `Port.enter`": `Channel.write` and `Channel.read`
  records now have a native carrier, `KernelRingPortContext`
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingChannels.swift:180`,
  a `PortEnterCaller` at `:488`). Its turn's work,
  `KernelRingChannelWork` (`:65`, `capture` `:86`), checks the handle,
  its type and its right (§9.3.2) under the table's lock, reserves the
  completion and parks the operands with it
  (`tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:447`,
  `deferWork`); a record refused there completes in the turn. After
  the turn's locks are dropped the entering thread drains the port
  (`drain`, `KernelRingChannels.swift:206`; one drainer, oldest first,
  `CompletionPort.swift:472`), pinning user memory through the
  `ChannelUserInput` and `ChannelUserOutput` the calls use, and each
  operation is carried out under the handle table, the pair and the
  port only if still live (`finish` `:241`, `isLive`
  `CompletionPort.swift:498`); a cancelled one completes as Cancelled
  and is not carried out. What §16.1 and 16-libtessera.md section 10
  give the calls is what the completions carry: the limits of 64 KiB
  and 64 handles (`write` `:279`, OutOfRange), ShouldWait for a full
  or an empty queue, PeerClosed, and for BufferTooSmall the bytes
  needed in the detail word (`read` `:402`). §10.5 rule 3, "in
  completion order per object", follows from the single drainer
  (`testABatchKeepsTheOrderOfItsSubmissions`,
  `testConcurrentEntersCarryOutEachOperationOnce`). Unstated by §10.5
  and decided by IP-076: that a turn parks rather than carries out,
  that a batch of channel operations is bounded by the port's
  capacity with the rest left in the ring, and that a caller that may
  not sleep takes its turn again after draining. Benchmarks
  `RingChannelBenchmarkTests` and
  `tests/TarwinIPCTests/PortDeferredWorkTests.swift` (16 against
  16,384 other channels, ports and pending operations). **Gaps that
  stand:**
  - No source outside `tarwin-ipc/kernel` and its tests names
    `KernelRingPortContext` or `KernelRingChannelWork`; `PortEnterCalls`
    is built over it only in the README (`tarwin-ipc/README.md:315`)
    and in `RingChannelTests.swift:61`. `TarwinIPCKernel` is not in
    the linked kernel's module list
    (`tessera/build/tarwin-kernel/build-kernel.sh:135`–`138` lists
    `TarwinIPC`, `TarwinIPCChannels` and `TarwinIPCObservers` only),
    and `PortCallMachine` is conformed to by tests and the libtessera
    target probe alone (`libtessera/Tests/TargetProbe/Kernel.swift:282`).
  - `Channel.call` records (`PortSubmissions.swift:84`, completion
    kind 10) are not parked: the work hands them to the machine's
    backend (`RingExecution.swift:288`, `callChannel`), and nothing in
    `tarwin-ipc/kernel/Sources` implements `callChannel`. §10.5 rule
    2's "channel operations" are, natively, the write and the read.
  - "or continuously when the port belongs to a process with a
    dedicated polling CPU": the parked operations are drained only
    from `withPort`, that is from `Port.enter`
    (`KernelRingChannels.swift:535`). `ringPollPass`
    (`Sources/TarwinIPCObservers/RingPolling.swift:71`) takes turns
    through a `RingPollMachine`, which only tests conform to
    (`tests/TarwinIPCTests/RingPollingTests.swift:38`,
    `tarwin-power/tests/TarwinPowerPolicyTests/PowerResourcePolicy.swift:27`);
    a native one would have to call `drain` after each turn, or a
    polled port's channel operations wait for a thread to enter.
  - No test of `RingChannelTests` cancels a parked operation through
    `Port.cancel` or closes its handle name; the cancelled path is
    tested on the queue alone
    (`PortDeferredWorkTests.testCancelledWorkIsNotCarriedOut`).
- Folded at 6370 (IP-077, the change of 6201; read, `CallSpaceTests`
  run: 10 passed), §16.5 with §10.5's `callChannel`. The gap the
  IP-076 entry above records ("`Channel.call` records … are not
  parked") has its store: `KernelCallSpace`
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelCallSpace.swift:54`)
  holds a fixed pool of `ChannelCallTable`s bound one per channel end,
  with a heap keyed by each table's earliest deadline (`nextDeadline`,
  `:133`); `begin` (`:263`), `activate` (`:291`), `abandon` (`:301`),
  `match` (`:319`), `cancel` (`:331`), `takeExpired` (`:340`),
  `takeClosed` (`:350`) and `expire(now:limit:ended:)` (`:367`) are the
  operations a call path needs. **Gap that stands:** the space is named
  only by its own tests (`CallSpaceTests.swift`,
  `CallSpaceBenchmarkTests.swift`); nothing in
  `tarwin-ipc/kernel/Sources` implements `callChannel` over it, no
  timer path calls `expire`, and `TarwinIPCKernel` is still not in the
  linked kernel's module list
  (`tessera/build/tarwin-kernel/build-kernel.sh:111`–`:157`). §16.5's
  "the caller blocks until the matching reply, the deadline, or the
  peer's closure" is therefore still not something a thread of a kernel
  does.

- Folded at 7069 (IP-078, the change of 6986; read, tests not run),
  §16.5 ("fails pending calls with `PeerClosed`. A caller's deadline
  expiring cancels its call; the server's reply to a cancelled call is
  discarded") with §10.5's `callChannel`. The first half of the gap
  of the IP-077 entry above ("nothing in `tarwin-ipc/kernel/Sources`
  implements `callChannel` over it, no timer path calls `expire`") is
  **closed in the package.**
  - `KernelCallRouting`
    (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelCallRouting.swift:45`)
    joins a channel pair's operations to `KernelCallSpace`: what ends
    a call (its reply, a peer close, a passed deadline, a
    cancellation) is parked on the call's completion port as deferred
    work, and a thread of the calling process that enters the port
    carries it out, copying the reply into the buffers the call named.
    A ring port context takes the routing with `join(_:)`
    (`KernelRingCalls.swift:56`); its `callChannel(words:)` (`:508`)
    is the asynchronous system call and the `channelCall` record of a
    submission ring, and `expireCalls(limit:)` (`:72`) is what a timer
    path calls when `ChannelCallMachine.callDeadlineChanged` (`:21`)
    told it of an earlier deadline.
  - Tests: `AsyncCallTests` (16 tests: reply, wake of a sleeper,
    handles in a reply, a reply too large, matching by transaction,
    deadline, cancellation, close of the name and of the peer, the
    ring path, another process on the same port) and
    `AsyncCallBenchmarkTests` (a call costs the same however many
    others are outstanding). They are in the registry's `ipc.kernel`
    entry through its filter.
  - IP-078 decides what the specification leaves open: which thread
    copies the reply (one of the calling process, on entering the
    port), and that a reply the call's buffers cannot hold fails the
    call with `BufferTooSmall` and is destroyed. Its row cites "§16.4
    rule 2 says the reply arrives as a completion"; that sentence is
    LibTessera's, not Tarwin §16.4 rule 2, which describes only the
    direct switch of a synchronous call. Tarwin's own words for the
    asynchronous form are §10.5's and §16.5's. Not a defect of the
    specification; the row's citation is its writer's.
  - **Gaps that stand.** `ChannelCallMachine` has one conformer, in
    the tests (`kernel/Tests/TarwinIPCKernelTests/Host.swift:374`),
    and `expireCalls` is called only by `AsyncCallTests`: no kernel
    timer calls it. `TarwinIPCKernel` is still not in the linked
    kernel's module list (`tessera/build/tarwin-kernel/build-kernel.sh`)
    nor in the conformance guest's, so §16.5 is still not something a
    thread of a kernel does.

- Folded at 7724 (IP-079, the change of 7622; read, tests not run),
  §13.13 ("the kernel memory charged to it (page tables, handles,
  objects, IPC buffers)") and §14.5 ("Kernel memory is charged to the
  job on whose behalf it is allocated"): a queued channel message's
  copied bytes are counted against the process that wrote it.
  `ChannelBufferAccounts`
  (`tarwin-ipc/Sources/TarwinIPCChannels/ChannelBufferAccounts.swift:28`)
  holds one account per process slot, named by a stamp of slot and
  generation (`open` `:93`, `close` `:108`, `bytes` `:118`); a queue
  charges on enqueue and records the stamp beside the message
  (`ChannelQueue.swift:196`), and gives the bytes back when the
  message leaves. Handle slots and copy-on-write pages (§16.1,
  messages of 16 KiB and more) are not counted here. Tests: 8 in
  `tests/TarwinIPCTests/ChannelBufferAccountTests.swift`, 6 in
  `kernel/Tests/TarwinIPCKernelTests/ChannelBufferTests.swift`.
  - **Standing:** `KernelChannelSpace.accounts` is optional and
    defaults to nil (`KernelChannelSpace.swift:87`, `:137`), and no
    source outside tests constructs a `ChannelBufferAccounts`. IP-079
    says "The composition adds `bytes(stamp)` to the `kernelBytes` of
    the memory manager's footprint"; no composition does, so no
    footprint a kernel reports includes these bytes yet.
  - The account is per process; §14.5's charge is to the job. It
    reaches the job only through the footprint sum of §13.13, which
    is the reading IP-079 takes. A write is never refused for its
    writer's footprint (the limit acts through jetsam), which the
    specification permits: §14.5 does not say an allocation fails at
    a job's limit.

- Folded at 8240 (IP-080, the change of 8221; read, tests run), §16.4
  rule 3 ("Messages of up to 128 bytes and 4 handles travel in
  registers and a per-thread message area, with no copy through kernel
  buffers"). Until this change the native kernel's context sent every
  message that carried a handle through the channel's queue (IP-065),
  so the handle half of rule 3 was not met there.
  - `ServiceArea.transit`
    (`tarwin-ipc/Sources/TarwinIPCChannels/DirectServiceCall.swift:86`)
    is storage for four `ObjectGrant`s per thread slot, held by
    `KernelServiceAreas`
    (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift:102`,
    `grants(_:)` `:135`). `deliver` (`DirectServiceCall.swift:28`),
    when the receiver's table is not locked, moves the handles out of
    the sender's table into that storage (`:53` to `:68`); the capability
    itself waits there, never a name. The thread the area belongs to
    installs them in its own process's table, all or none
    (`ServiceTransit.install`, `:117`; `takeArea`,
    `KernelServiceContext.swift:743`), and a reply's handles are
    installed the same way by the caller (`:527` to `:540`).
  - Not in the specification, chosen by IP-080 and recorded here: what
    happens when the receiving table has no room. §16.4 names no such
    case. A `Channel.call` whose reply's handles do not fit fails with
    `TooManyHandles` and the handles are closed. A `Service.receive`
    fails with `TooManyHandles` and the request stays in the thread's
    area (the thread keeps a reference to the end, `:773` to `:781`)
    for that thread's next `Service.receive` on the same end;
    meanwhile its `Service.receive` on another end or its
    `Channel.call` fails with `BadState` (`:398`, `:426`). A retained
    request whose call is no longer being served is dropped with its
    handles by the thread's next call (`owesRequest`, `:793`), a call
    that ends before its caller took a direct reply closes the reply's
    handles (`:605` to `:609`), and `KernelServiceAreas.discard(slot:retire:)`
    (`:147`) closes what a thread that ended left.
  - Run here: `ServiceTransitTests` (3 passed),
    `ServiceContextTests` (16 passed: one and four handles with the
    direct switch, a full table on either side, a retained request
    whose call ended, discard) and `ServiceContextBenchmarkTests` (2
    passed: the round trip with and without a handle, 16 against 8,192
    bound services). `check-embedded.sh` was not run.
  - **Standing:** no source outside `tarwin-ipc` names
    `KernelServiceAreas`, `ServiceTransit` or `discard(slot:` (searched
    every package), so no kernel calls `discard` when a thread ends,
    and the gap above is unchanged: nothing in the kernel image
    implements `ServiceCallMachine` or registers these providers. The
    rule is met by the mechanism, in no booted kernel. The section
    stays Mechanism.

### §17 Time and timers — Partial

- §17.1: clocks `tarwin-time/Sources/TarwinTime/OneShotTimers.swift:2`; slew
  limit `SystemClocks.swift:94`; `LeapSmear.swift`.
- §17.2: slack and wake timers `OneShotTimers.swift:53`, `:235`.
  Rule 3's per-CPU deadline timers run on a machine for all three
  architectures: `tarwin-time/tests/ArmDeadlineProbe/run.sh` (generic timer),
  `tests/RvDeadlineProbe/run.sh` (Sstc) and `tests/X64DeadlineProbe/run.sh`
  (local APIC in TSC-deadline mode under KVM, TS-106). Gap: the x64 run on
  this build host uses the corroborated-rate image, because the host hides
  the invariant-TSC bit; the strict image is shown to refuse there and has
  not run to completion on a host that reports an invariant TSC.
- Re-read at 2443, no new gap in the mechanism: the five clocks
  `OneShotTimers.swift:2`; calibration against a second reference
  `CounterCalibration.swift:14`; the time page `TimePage.swift`,
  `PublishedClocks.swift`, read without a call by
  `libtessera/Sources/LibTesseraNative/Time.swift`; coalescing within slack
  `Counters.swift:70`, `OneShotTimers.swift:623`; no tick for a lone thread
  `tarwin-sched/Sources/TarwinSched/BootstrapCPU.swift:2330`.
- Re-read clause by clause, caller by caller, at 2839. The citations
  above moved: the five clocks are `TimerDomain`
  (`tarwin-time/Sources/TarwinTime/OneShotTimers.swift:1`), the slack
  bands `TimerTolerance` (`:34`) and `backgroundSlack`
  (`Counters.swift:63`), the 500 ppm budget `SystemClocks.swift:58`, the
  step and the slew `:91` and `:103`. The mechanism of `tarwin-time` is
  as recorded. What the re-read adds is who uses it.
  - **Gap, §17.2 rule 1 ("Timer objects fire at a deadline on a clock"):**
    there are two timer tables and the system calls reach the one that
    has no clock. `Timer.create`, `Timer.set`, `Timer.setPeriodic` and
    `Timer.cancel` are `TimerCalls`
    (`tarwin-ipc/Sources/TarwinIPCObservers/TimerCalls.swift`) over
    `TimerTable` (`TimerObjects.swift`). `Timer.create` takes Monotonic
    or Boottime (`TimerCalls.swift:68`, as 16-libtessera.md section 8
    has it) and hands the clock to the context; the table's `register`
    does not take it, a slot has no field for it, and the context
    protocol gives every timer one instant, "the kernel monotonic time"
    (`TimerCaller.withTimers`, `TimerCalls.swift:19`). A Boottime timer
    is therefore a Monotonic one: after a sleep it fires late by the
    time slept. The only conformer is the hosted kernel
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:30`),
    which records the clock by object and never reads it, because that
    kernel does not sleep. `OneShotTimers` of `tarwin-time`, which has
    the five clocks, a queue per clock and the conversion of a UTC
    deadline (`WakePlan.swift:23`), is constructed outside tests only
    for thread sleeps in the hosted kernel (`Kernel.swift:38`) and in
    the conformance guest (`conformance/guest/Sources/GuestCases/PowerWake.swift:306`).
  - **Gap, §17.2 rule 1 ("a slack the caller states or the thread's QoS
    implies"):** no timer gets a slack from its thread's class.
    `TimerCalls` passes the caller's `slack` word as it is
    (`TimerCalls.swift:104` to `:117`); the bands exist
    (`TimerTolerance`) and so does the mapping from a scheduling class
    (`timerTolerance(forSchedulingClass:)`,
    `tarwin-sched/Sources/TarwinSched/TimerPolicy.swift:9`), which no
    source calls. See open question 19: LibTessera gives slack 0 the
    meaning "precise", so the call has no way to leave the slack to the
    class.
  - §17.2 rule 1 ("coalesces timers within their slack"): `TimerTable`
    orders its programming by the end of each window
    (`TimerObjects.swift:257`, `nextDeadline`) and fires everything due
    at a turn (`:459`). **Gap:** `nextDeadline` has no caller outside
    tests; the hosted kernel calls `fireDue` on its own turns
    (`Kernel.swift:225`) and programs nothing from the table.
  - **Gap, §17.2 rule 2 ("Timers marked as wake sources wake the system
    from sleep"):** `TimerTable.arm` checks the entitlement for the
    `Wake` option and then drops the option
    (`TimerObjects.swift:396` to `:401`; `TimerSlot`, `:8`, has no field
    for it). Nothing carries a timer object's deadline to the wake plan
    of §26.2: `nextWake(preparingSleep:)` (`WakePlan.swift:56`) reads
    `OneShotTimers`, which holds no timer object. The entitlement
    itself is `tessera.power.wake`, now in §25.4 (TW-038, see §25).
  - §17.2 rule 2 ("others are deferred while the system sleeps"):
    follows from evaluating against Monotonic time, in both tables;
    `OneShotTimers` also refuses a sleep that a Monotonic wake source
    could not end (`TimerSleepAdmission`, `OneShotTimers.swift:29`).
  - **Gap, §17.1 (`Monotonic` "not advancing during system sleep",
    `Boot` "including sleep"):** `SystemClocks.suspend` and `resume`
    (`SystemClocks.swift:113`, `:123`) make the difference, through
    `PublishedClocks.update(.suspend)` and `.resume(sleptNS:)` under the
    `Power` resource (`PublishedClocks.swift:50`). No source calls
    either: the suspend path of `tarwin-power` takes a `TimerWakePlan`
    and tells no clock that the system slept or for how long
    (`tarwin-power/Sources/TarwinPower/SystemSleep.swift`,
    `TarwinPowerHosted/HostedSuspendPlatform.swift:154`).
  - **Gap, §17.1 ("set only by the time service through the `Clock`
    resource", "slews UTC at most 500 ppm and steps it only at boot or
    by explicit administrative action", "leap seconds are smeared over
    24 hours"):** the kernel operations are `stepUTC`, `slewUTC` and
    `scheduleLeap` (`LeapSmear.swift:43`, window `:6`), reached through
    `PublishedClocks.update`, which compares a resource word the caller
    supplies. No system call reaches them (open question 20), and no
    source outside tests calls `update`, except
    `tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`,
    which calls an initializer `PublishedClocks` no longer has (it now
    takes the two resources). UTC is therefore absent on every kernel:
    the hosted kernel starts its clocks without one (`Kernel.swift:100`).
  - **Gap, §17.1 ("calibrated at boot against the firmware-reported
    frequency and, where available, a second reference"):**
    `BootCounterRate` (`CounterCalibration.swift:22`) has no caller
    outside the tests and the deadline probes; the linked kernel
    (`tessera/build/tarwin-kernel`) constructs no `SystemClocks`, and
    the hosted kernel's counter is the host's clock in nanoseconds.
  - **Gap, §17.1 ("Every process maps the kernel time page"):** the
    hosted kernel writes the page (`Kernel.swift:102`) and maps it into
    no process; its only reader is a test. The linked kernel has no time
    page. LibTessera's reader (`libtessera/Sources/LibTesseraNative/Time.swift:43`)
    has nothing to be given. See §10.4.
  - `ThreadCpu`, `ProcessCpu`: `Time.read` takes the five selectors
    (`tarwin-syscall/providers/Sources/TarwinKernelCalls/TimeCalls.swift:10`)
    and CPU-time queues are bound to one thread or process
    (`TimerClockBinding`). `TimeCallClock` is implemented by the hosted
    kernel only; `TimeDetailsSource` (`Time.resolution`,
    `Time.realtimeDetails`) by no source.
  - Status changed from Mechanism to Partial: rule 1's class slack and
    rule 2's wake timers are not behind the timer calls in any form.
- §17.1 at 3575 (AH-044, folded at 3607; read, tests not run). The
  hosted machine can now be given what a calibration checks against:
  the frequency firmware reports for the counter, right, wrong or
  absent; a second reference that wraps, has its own error and takes
  time to read; a per-CPU counter skew; and a real-time clock in the
  reset domain that survives resets and soft reboot
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/TimeHardware.swift:14`
  `HostedReferenceTimer`, `:86` `installTimeHardware`, `:139`
  `readCounter`, `:212` `passTime`). **Gap that remains:** no source
  outside `tarwin-arch-hosted` and its tests names any of these, so
  `BootCounterRate` and the cross-CPU rendezvous of `tarwin-time` are
  still not run against them, and the calibration gap above stands as
  written.

- §17.1, §17.2 at 3636 (IP-071, folded at 3717; `TimerClockTests` run
  here, 10 tests passed). The timer table behind the system calls now
  has a clock and a wake mark, which closes the first and third gaps of
  the re-read of 2839 in the table itself. `Timer.create`'s clock word
  is `TimerClock` (`tarwin-ipc/Sources/TarwinIPCObservers/TimerObjects.swift:11`)
  and `register` takes it (`:303`); a slot keeps it and whether its
  arming is a wake source (`:47`, `:49`). The table is driven with
  Monotonic instants and holds the time slept (`slept`, `:97`;
  `systemSlept(for:)`, `:297`), so a Boot timer whose deadline passed in
  a sleep is due at the first turn after it and a Monotonic one is not;
  `nextDeadline` (`:275`) covers both clocks, `nextWakeBoot` (`:289`) is
  the earliest window end among armed Boot wake sources, and
  `monotonicWakeSources` (`:101`) counts those a sleep cannot carry
  (TS-088). **Gaps that remain:**
  - No source outside the tests calls `systemSlept`, reads
    `nextWakeBoot` or `monotonicWakeSources`, or programs a timer from
    this table's `nextDeadline` (searched in every package and in
    `tessera/build`). The one conformer of `TimerCaller` is still the
    hosted kernel
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:30`),
    which does not sleep and calls `fireDue` on its own turns. So
    "Timers marked as wake sources wake the system from sleep" (§17.2
    rule 2) has its instant and nothing that sets a wake alarm to it:
    the wake plan of §26.2 (`tarwin-time`, `WakePlan.swift`) still reads
    `OneShotTimers`, which holds no timer object, and `tarwin-power`'s
    suspend path names neither table of `tarwin-ipc`.
  - Two clocks only. A timer object is Monotonic or Boot, as
    16-libtessera.md section 8 has it; §17.2 rule 1's "a deadline on a
    clock" is met for those two and the table has no UTC or CPU-time
    timer, which no call asks for.
  - The class slack of rule 1 (open question 19) and the gaps of §17.1
    on `SystemClocks.suspend` and `resume`, UTC, calibration and the
    time page are unchanged: this change gives the timer table its own
    count of the time slept and does not tell the clocks.

- §17.2 at 4299 (IP-073, folded at 4400; `TimerSpaceTests` run here,
  13 tests passed). The native kernel has its timer objects:
  `KernelTimerSpace`
  (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelTimerSpace.swift:74`)
  pools them in storage its creator supplies and keeps their deadlines
  in shards, one `TimerTable` behind one spin lock each, which a kernel
  sizes at one per CPU ("Deadline timers are programmed on the per-CPU
  architectural timer", rule 3); a timer joins the shard of the CPU that created it
  (`create(ownerJob:cpu:)`, `:341`). `KernelTimerContext`
  (`KernelTimerContext.swift:37`, `TimerCaller` at `:108`) puts
  `TimerCalls` over the native call context. Each shard publishes its
  earliest deadline (`nextDeadline(shard:)`, `KernelTimerSpace.swift:223`) and the machine is
  told when a call made it sooner (`TimerCallMachine.timerDeadlineChanged`,
  `KernelTimerContext.swift:21`); `fire(shard:now:ports:)`
  (`KernelTimerSpace.swift:262`) is what a CPU's timer interrupt calls. The space forwards
  `systemSlept(for:)`, `nextWakeBoot` and `monotonicWakeSources`
  (`KernelTimerSpace.swift:276`, `:289`, `:302`) to every shard, and `wakeEntitled` asks the
  machine for `tessera.power.wake` at each call
  (`KernelTimerContext.swift:14`, `:111`). The cost of a timer does not
  grow with the number armed
  (`kernel/Tests/TarwinIPCKernelTests/TimerSpaceBenchmarkTests.swift:104`).
  The hosted kernel's conformer was changed with it (`withTimers` now
  takes the source name,
  `tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:56`).
  **Gaps that remain:**
  - No source outside the tests constructs a `KernelTimerSpace` or
    conforms to `TimerCallMachine`, and `tarwin-ipc/kernel` is not among
    the linked kernel's modules (§16, the re-read of 4400). So nothing
    programs an architectural timer from `timerDeadlineChanged`, calls
    `fire` from a timer interrupt, calls `systemSlept` or reads
    `nextWakeBoot`: the first gap of the 3636 entry stands, now with the
    native space as the thing that is not driven.
  - IP-073 states one itself: timers armed through a port's submission
    ring arrive under the port lock, before the shard lock, and are not
    covered natively.
  - The class slack of rule 1 (open question 19) is unchanged: the
    context passes the caller's slack word.

- §17.1 at 4470 (TS-126 to TS-129; `TarwinTimeHostedTests` run here, 16
  tests passed, and `CounterExchangeTests`, 7 passed; the kernel profile
  of `tarwin-time` holds on the three targets). The hosted machine's
  time hardware of AH-044 now has a user, the nested package
  `tarwin-time/hosted` (`TarwinTimeHosted`):
  - "calibrated at boot against the firmware-reported frequency and,
    where available, a second reference":
    `HostedMachine.bootCounterFrequency`
    (`tarwin-time/hosted/Sources/TarwinTimeHosted/BootCalibration.swift:56`)
    runs `BootCounterRate` against the machine's wrapping reference
    through `ReferenceCounter`
    (`tarwin-time/Sources/TarwinTime/ReferenceCounter.swift`), accepts
    the reported frequency alone where there is no reference, and
    refuses a machine whose report is absent or contradicted.
  - One `Monotonic` on every CPU: `CounterExchange`
    (`tarwin-time/Sources/TarwinTime/CounterExchange.swift`), run
    between two hosted CPUs by `HostedTimekeeper.checkPeerCounter`
    (`hosted/Sources/TarwinTimeHosted/Timekeeper.swift`), finds a CPU
    whose counter is skewed.
  - `Monotonic` "not advancing during system sleep", `Boot` "including
    sleep": `HostedTimekeeper.sleep` publishes the suspend and the
    resume around a park and is tested over the machine's wake alarm.
  - UTC "set only by the time service through the `Clock` resource":
    the timekeeper starts with no UTC and reads no real-time clock
    (TS-127); a test plays the time service with the reset domain's
    real-time clock.
  **Gaps that remain:** `HostedTimekeeper` is constructed by the tests
  only. The hosted kernel (`tessera/build/tarwin-hosted`) still starts
  its own `SystemClocks` uncalibrated, the suspend platform of
  `tarwin-power` (`HostedSuspendPlatform.parkBootCPU`) does not call
  `sleep`, and no system call carries the time service's `Clock`
  operations (open question 20). The native kernel calibrates nothing.
- §17.2 rule 2 at 4518 (TS-130; `TimerObjectSleepTests` run here, 3
  tests passed). The wake plan of a system sleep now covers timer
  objects. `SystemSleepTimers`
  (`tarwin-time/Sources/TarwinTime/SleepTimers.swift:27`) folds every
  `OneShotTimers` queue (`include`, `:39`) and every table of timer
  objects (`includeTimerObjects`, `:54`, from the table's `nextWakeBoot`
  and `monotonicWakeSources`) into the one `TimerWakePlan` and
  `TimerSleepAdmission` that `SystemSleep.admit` of `tarwin-power`
  takes; `TimerWakePlan.atMonotonic` (`:7`) is the plan a running CPU
  programs its timer from, given a table's `nextDeadline`. On the hosted
  machine `HostedTimekeeper.sleep(authorizedBy:timers:park:afterWake:)`
  (`tarwin-time/hosted/Sources/TarwinTimeHosted/Timekeeper.swift`) makes
  the fold with the clocks held, refuses a sleep over a Monotonic wake
  source or a wake already owed, and gives `park` the counter value for
  the machine's wake alarm.
  `tarwin-time/hosted/Tests/TarwinTimeHostedTests/TimerObjectSleepTests.swift`
  runs it over the real `TimerTable` of `tarwin-ipc`: a Boot wake
  source's window end is where the sleep ends, a Boot timer that is no
  wake source and falls inside the sleep does not end it and is due at
  the first turn after, a Monotonic timer is as far off after the sleep
  as before, and a queue and a table share one alarm. This closes, for
  the fold and for the hosted timekeeper, "Nothing carries a timer
  object's deadline to the wake plan of §26.2" of the 2839 re-read.
  **Gaps that remain:** `HostedTimekeeper` is still constructed by tests
  only; the suspend path of `tarwin-power`
  (`TarwinPowerHosted/HostedSuspendPlatform.swift`) and the hosted
  kernel build no `SystemSleepTimers`, and the native kernel has no
  sleep path that reads `KernelTimerSpace.nextWakeBoot`. The test's
  table is one `TimerTable`, not the sharded `KernelTimerSpace`, whose
  two words are the same over every shard. Class slack (open question
  19) and the `Clock` calls (open question 20) are unchanged.
- §17.1 at 5293 (TS-131; `BootCalibrationTests` run here, 12 tests and
  one benchmark passed, `HostedTimekeeperTests` passed, and the kernel
  profile of `tarwin-time` holds on the three targets). "calibrated at
  boot against the firmware-reported frequency and, where available, a
  second reference" is now one procedure of the kernel profile,
  `calibrateCounter`
  (`tarwin-time/Sources/TarwinTime/BootCalibration.swift`), which the
  hosted machine's `bootCounter` calls and any port can: it corroborates
  an exact report against the reference, accepts it alone where there
  is no reference, and measures a counter nothing states exactly (an
  x64 processor without CPUID leaf 15H) from two agreeing comparisons.
  **Gap that remains:** the native kernel still calibrates nothing;
  `archCounterFrequency` of `tessera/build/tarwin-kernel`
  (`ArchX64.swift`) reads the CPUID leaves itself, takes leaf 16H's
  nominal frequency as the counter's and reads no second reference.
- Re-read clause by clause, caller by caller, at 5284, last re-read at
  2839; the change of 5274 (IM-026 to IM-030) is folded here. Every
  symbol below was searched for in the sources of every package and of
  `tessera/build`, outside tests, fuzz targets and benchmarks. No test
  was run and the image was not rebuilt to completion here (Overall 1).
  - **§17.1 ("Sources are the architectural counters ... calibrated at
    boot against the firmware-reported frequency and, where available,
    a second reference"), now partly in the linked kernel.** The
    scheduler stage constructs the first `SystemClocks` of a linked
    kernel (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:254`),
    from the counter and the rate the machine states: `CNTFRQ_EL0` on
    aarch64 (`ArchAarch64.swift:430`), CPUID leaf 15h, else 16h, on x64
    (`ArchX64.swift:379`), the device tree's `timebase-frequency` on
    rv64 (`ArchRv64.swift:238`). A machine that states no rate is
    refused and stays at the memory stage (IM-026). This replaces "the
    linked kernel ... constructs no `SystemClocks`" of 2839.
    **Gaps:**
    - No second reference. The calibration procedure of the kernel
      profile (`calibrateCounter`,
      `tarwin-time/Sources/TarwinTime/BootCalibration.swift`, TS-131,
      the entry of 5293 above) is called by the hosted machine only;
      the composition takes the stated rate as it is, and the x64 file
      says so ("calibration against a platform timer is not composed",
      `ArchX64.swift:378`). An x64 processor whose CPUID states neither
      leaf is refused, where the procedure could have measured the
      rate.
    - On aarch64 the counter read is `CNTPCT_EL0`
      (`archCounter`, `ArchAarch64.swift:434`, `armPhysicalCounter`),
      where §17.1 names `CNTVCT_EL0`. The architecture package's own
      comment leaves the virtual counter to "composition code that has
      proved the virtual offset"
      (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:215`);
      LibTessera's reader is specified over `CNTVCT_EL0`
      (`libtessera/Sources/LibTesseraNative/Time.swift:36`). The two
      counters agree only where the virtual offset a process sees is
      zero; nothing in the composition sets or checks that yet, and it
      has no process to see it. To settle when the time page is mapped.
    - The clock is the boot processor's alone: no `CounterExchange`
      with another processor, since none is started.
  - **§17.1 (`Monotonic`, `Boot`, `UTC`)**: the composition's clock is
    read for one purpose, converting the run queue's slice end
    (`reschedule`, `Scheduler.swift:175`). Nothing calls `suspend`,
    `resume`, `stepUTC`, `slewUTC` or `scheduleLeap` on it: the
    suspend, UTC and leap gaps of 2839 stand for the linked kernel. On
    the hosted side they have moved since 2839: `HostedTimekeeper`
    (TS-126 to TS-130) and `HostedClockedSuspendPlatform`
    (`tarwin-power/hosted-clocks/Sources/TarwinPowerHostedClocks/ClockedSuspendPlatform.swift:103`,
    §26) tell a clock how long the machine slept; the hosted kernel
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:101`)
    still starts its own clock at a fixed 1 GHz and uses neither.
    Open question 20 (no call carries the `Clock` operations) is
    unchanged.
  - **§17.1 ("Every process maps the kernel time page")**: unchanged.
    `PublishedClocks` is constructed by the hosted timekeeper and by
    `tessera/build/tarwin/Sources/TarwinW1Bootstrap/ClockPage.swift:49`,
    which still calls an initializer that no longer exists;
    `TimePageWriter` by the hosted kernel (`Kernel.swift:103`), which
    maps the page into no process. The linked kernel writes no time
    page.
  - `ThreadCpu`, `ProcessCpu`: unchanged. `TimeCallClock` has the hosted
    kernel as its one conformer
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Calls.swift:26`)
    and `TimeDetailsSource` none.
  - **§17.2 rule 3 ("Deadline timers are programmed on the per-CPU
    architectural timer (generic timer, TSC-deadline, Sstc `stimecmp`);
    there is no periodic tick on idle CPUs or on CPUs running a single
    thread"), now in the linked kernel for the scheduler's own
    deadline.** The comparator is the EL2 physical timer on aarch64
    (`archSetTimer`, `ArchAarch64.swift:323`), the local APIC's
    TSC-deadline register on x64 (`ArchX64.swift:292`, after a check of
    x2APIC, the invariant counter and the deadline timer, `:268`) and
    `stimecmp` on rv64 (`ArchRv64.swift:163`), programmed in counter
    units from `BootCPU.Dispatch.programDeadline`
    (`tessera/build/tarwin/Sources/TarwinBootstrap/BootCPU.swift:49`)
    and stopped when the interrupt is taken; there is no periodic tick
    (IM-028). **Gaps:**
    - Only the slice end is ever programmed: `reschedule` passes
      `timers: .none` ("No timer object exists yet",
      `Scheduler.swift:173`, `:176`). `programDeadline` has the case
      that folds a timer deadline in (`.atBoot`), and nothing supplies
      one: `KernelTimerSpace` is still constructed by no source outside
      tests, `TimerCallMachine` has no conformer, and `TarwinIPCKernel`
      is not among the image's modules. So no timer object fires on a
      target, as at 4400.
    - The rv64 composition enables the comparator with no check of its
      own that the hart has Sstc (`archStartTimer`, `ArchRv64.swift:155`,
      returns true unconditionally), and `ArchRv64.swift` reads no
      extension list; the refusal IM-028 states for "a processor
      without the named timer" is visible in the x64 path (CPUID) and
      the aarch64 path (the interrupt controller must be found). Whether
      the rv64 entry assembly refuses a hart without Sstc was not
      traced here.
  - §17.2 rule 1 (class slack): unchanged. `timerTolerance(forSchedulingClass:)`
    (`tarwin-sched/Sources/TarwinSched/TimerPolicy.swift:9`) still has
    no caller; open question 19 stands.
  - §17.2 rule 2 (wake sources): the fold exists in three places
    outside tests now (`SystemSleepTimers` in
    `tarwin-power/Sources/TarwinPower/SuspendCycleSuite.swift:37`, the
    clocked suspend platform above, and the hosted timekeeper), all
    hosted; `systemSlept`, `nextWakeBoot` and `monotonicWakeSources` of
    the timer tables still have no reader outside `tarwin-ipc` and the
    tests. No native sleep path exists.
  - Status stays Partial.
- §17.1 at 5319 (TS-132; `AcpiReferenceTimerLookupTests`,
  `EventTimerBlockTests`, `PlatformCalibrationTests` and the boot
  calibration tests run here and passed, the kernel profile of
  `tarwin-time` holds on the three targets, and
  `tarwin-time/tests/X64ReferenceTimerProbe/run.sh` passed under
  QEMU 6.2 with KVM on q35, with and without the event timer). The
  second reference "where available" no longer needs a port to find
  it: `findAcpiReferenceTimers` reads the power-management timer and
  the event timer out of firmware's ACPI tables, and
  `calibrateCounter(report:acpiRootPointer:memory:policy:bus:)`
  (`tarwin-time/Sources/TarwinTime/PlatformReferenceTimers.swift`)
  calibrates against the event timer, else the power-management timer,
  from the boot information block's root pointer and a bus of port and
  register reads. The probe measures the time-stamp counter against
  both timers of a real machine model, finds the two measurements
  agree, and sees a frequency one percent off refused. Comparisons
  whose reads trap to a hypervisor are stretched (`maximumNS`).
  **Gap that remains:** composition only. `archCounterFrequency` of
  `tessera/build/tarwin-kernel` (`ArchX64.swift`) still does not call
  it; it needs a `FirmwareTableMemory` over the direct map, a
  `PlatformTimerBus` over port reads and `mapDeviceRegisters`, and
  `x64CounterFrequencyReport` for the CPUID leaves. The probe's host
  stated no time-stamp counter frequency (no CPUID leaf 15H, no
  hypervisor timing leaf, no `tsc_freq_khz`), so the measurement was
  checked against the second timer and not against a host statement.

### §18 Interrupts, exceptions and traps — Partial

- §18.1: pseudo-NMI plan
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/GICPriority.swift:63`; x64
  remapped messages `tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift:177`.
  On aarch64 `tarwin-arch-aarch64/tests/PreemptionProbe/run.sh` programs
  QEMU's GICv3 and the EL2 timer with the package's Swift code and takes
  timer interrupts through it; a kcore interrupt-masking spin lock over the
  priority mask holds a due interrupt off for its critical section.
  `tarwin-arch-aarch64/tests/LPIProbe/run.sh` programs QEMU's ITS and LPI
  tables through `ArmGICRedistributorMMIO.enableLPIs` and
  `ArmGICITSCommandQueue` (AA-049) and takes ITS-translated events as LPIs:
  delivered, held by the interrupt mask, disabled, cleared and unmapped. To
  verify: a device raising its own MSI through GITS_TRANSLATER, and GICv4.1
  direct injection, which QEMU 6.2 does not model.
- §18.2 rule 1: the acknowledge-and-mask, post, complete-and-unmask state
  machine is `tarwin-device/Sources/TarwinDevice/Interrupt.swift:13`
  (`DriverInterrupt.deliver`, `complete`, `revoke`), bound to a port in
  `PortInterrupt.swift` and reached from `Interrupt.complete` through
  `InterruptCall.swift:44`. Rule 3: MSI and MSI-X inventory and per-slot
  vector allocation `MessageSignaledInterrupts.swift` (`MsiXVectorAllocator`),
  programming `MsiProgramming.swift`, `MsiXProgramming.swift`; the
  allocation call `Interrupts.swift:225` (`SlotAllocateVectorsQuery`).
  **Gap, read at 2449:** routing "to the CPUs on which the driver's threads
  run" and the IOMMU remapping are obligations the call places on an
  `allocate` closure its context supplies; no source implements that
  closure, and `InterruptsCallContext`, `InterruptCallContext`,
  `MsiConfigPlatform` and `MsiXTablePlatform` have conformers only in host
  tests and the virtio qtest tool. No architecture interrupt handler calls
  `DriverInterrupt.deliver`. Rule 2 (5 µs wake-up latency) is unmeasured.
  At 2474 the hosted machine models rule 3 (AH-021):
  `allocateMessageVectors(slot:count:target:)`, `signalMessage` and
  `routeMessageVector`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MessageVectors.swift:50`,
  `:121`, `:133`) allocate per device slot, route to a CPU, and refuse
  a message from a slot that does not hold the vector, the hosted form of
  remapping. **Gap:** none of them is called outside `tarwin-arch-hosted`,
  so it is not yet the `allocate` closure above.
- §18.3: `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:1444`,
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/Invalidation.swift`.
  Address-space identifiers come from kcore
  `kcore/Sources/KCore/ContextIDGenerations.swift` (KC-025): generations, a
  lock-free switch while an address space keeps its identifier, and one
  local flush per CPU when a generation ends. aarch64 binds it in
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/AddressSpaceID.swift`
  (`armAssignASID`, the scheduler form of `switchArmUserRoot`; AA-050), and
  `tarwin-arch-aarch64/tests/LiveTranslationProbe/run.sh` switches two roots
  under distinct ASIDs and across a generation change on QEMU. x64 binds
  it in `tarwin-arch-x64/Sources/TarwinArchX64/AddressSpaceID.swift`
  (`switchX64UserRoot`, `X64TranslationEpoch`, `X64ProcessorPCIDs`; AX-051)
  and rv64 in `tarwin-arch-rv64/Sources/TarwinArchRv64/AddressSpaceID.swift`
  (`switchRv64UserRoot`, `switchRv64UserRootUntagged`, `rv64ProbeASIDBits`;
  AR-055). Neither can invalidate on another CPU without an IPI, so a
  per-address-space epoch makes a CPU that was not sent an edit drop the
  identifier when it next installs it. Each port's
  `tests/LiveTranslationProbe/run.sh` runs the switches on QEMU; the x64
  one also on the host CPU under KVM where that exists, since QEMU 6.2's
  emulated CPU has no PCIDs. Gap: no scheduler calls any of the three
  switches, and nothing yet advances an epoch or acknowledges one from the
  tarwin-mm revocation path.
  Remote function calls queue in kcore
  `kcore/Sources/KCore/RemoteCall.swift` (KC-024). On aarch64
  `tarwin-arch-aarch64/tests/IPIProbe/run.sh` sends reschedule, remote-call
  and stop IPIs between two QEMU CPUs through
  `ArmGICRedistributorMMIO.installKernelIPIs` and `armSendKernelIPI`
  (AA-048): stop is delivered while the target masks ordinary interrupts
  and the stopped CPU is then off. On x64
  `tarwin-arch-x64/tests/IPIProbe/run.sh` does the same between two QEMU
  CPUs through `x64SendKernelIPI` and `x64BroadcastStop` (AX-050): stop is
  an NMI and arrives while the target has interrupts off. On rv64
  `tarwin-arch-rv64/tests/IPIProbe/run.sh` does the same between two QEMU
  harts through `rvSendKernelIPI`, `rvClaimExternalInterrupt` and
  `Rv64OrdinaryInterruptMask` (AR-054), on interrupt files its firmware
  performs: stop arrives while the target holds every other interrupt
  back, and the hart, started through `tarwin_rv64_secondary_entry`, is
  then stopped in firmware. To verify: the scheduler and the
  shootdown path posting to these queues in a linked kernel.
  `tarwin-arch-aarch64/tests/ShootdownProbe/run.sh` proves the broadcast
  on two QEMU CPUs that entered one address space under one ASID from the
  generation allocator (decision AA-055): CPU 0 edits a leaf, and CPU 1,
  asked through a mailbox, reads the address. After a local `tlbi vale1`
  CPU 1 still reads the old frame, which is the control; after the
  `ArmLiveEditSequence` or an `ArmTlbiInvalidationPlan` alone (single page,
  and the range form where ID_AA64ISAR0_EL1 reports it) CPU 1 reads the new
  frame, takes a permission fault on a page made read-only that it had just
  written, and a translation fault on a page unmapped.
  x64 has no broadcast instruction on most CPUs:
  `tarwin-arch-x64/Sources/TarwinArchX64/Shootdown.swift` (AX-055) runs
  an invalidation on one CPU by what it has installed (`x64RunShootdown`)
  and sends it to another as a kcore remote call (`x64SendShootdown`,
  `x64ServeShootdown`), with `x64BroadcastShootdown` for INVLPGB.
  `tarwin-arch-x64/tests/ShootdownProbe/run.sh` proves the IPI form on two
  QEMU CPUs, emulated and the host's under KVM: the same control and edits
  as on aarch64, and with PCIDs an edit of an address space the other CPU
  has left, with and without INVPCID. Gap: INVLPGB is not executed
  anywhere, and nothing in a linked kernel sends a shootdown.
  rv64 has no broadcast instruction at all: its fences, SINVAL.VMA
  included, reach the hart that executes them.
  `tarwin-arch-rv64/Sources/TarwinArchRv64/Shootdown.swift` (AR-064) runs
  an invalidation on one hart (`rv64RunShootdown`) and sends it to another
  as a kcore remote call (`rv64SendShootdown`, `rv64ServeShootdown`).
  `tarwin-arch-rv64/tests/ShootdownProbe/run.sh` proves it on two QEMU
  harts: the same control and edits, and an edit of an address space the
  other hart has left, with SFENCE.VMA and, on a QEMU with Svinval, with
  SINVAL.VMA. Gap: nothing in a linked kernel sends a shootdown.
- §18.5: page retirement `tarwin-mm/Sources/TarwinMM/PageHealth.swift:4`.
  Error classification per architecture
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/RAS.swift:250`,
  `tarwin-arch-x64/Sources/TarwinArchX64/CorrectedMemory.swift:71`,
  `tarwin-arch-rv64/Sources/TarwinArchRv64/MemoryError.swift:7`; each and
  `PageHealth.swift:75` end in a `terminateUserMappings` disposition.
  The specification was corrected at 2443 (TW-027): such a process reports
  `Crashed` and its crash report carries the cause `MemoryError` and the
  retired page, since neither the kernel's `ExitReason`
  (`tarwin-object/Sources/TarwinObject/ProcessExecution.swift:3`) nor
  LibTessera's `ProcessInfo.TerminationReason`
  (`libtessera/Sources/LibTesseraNative/Processes.swift:73`) has another
  value. **Gap:** nothing consumes `terminateUserMappings` to end a process
  or to write that crash report.
- At 2460: the hosted machine has §18.4 and §18.5 as a machine model:
  `takeException`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Exceptions.swift:170`)
  saves and restores the interrupt mask around the kernel's handler and
  gives it a disposition (`hostedExceptionDisposition`, `:65`);
  `injectMemoryError`, `resolveMemoryError` and `retirePage`
  (`MemoryErrors.swift:362`, `:418`, `:433`) report an error in a host
  page, decide count, retire, terminate the mappers or panic from who
  holds the page, and unmap it. Tests:
  `tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/ExceptionAndMemoryErrorTests.swift`.
  **Gap:** no source outside `tarwin-arch-hosted` calls any of the four;
  the hosted kernel (`tessera/build/tarwin-hosted`) installs no exception
  handler and resolves no memory error, so the gap above stands there too.
- §18.2 rule 1 has run against one emulated interrupt controller:
  `device.interrupts` (`conformance/check-devices-guest.sh`, aarch64) binds
  two `edu` devices' wired lines of QEMU's GICv3 through
  `DeviceSlot.interrupts`, `BoundDriverInterrupt` and `Interrupt.complete`,
  and shows mask-before-post, no redelivery until completion, refire after
  it, and revocation. **Gap:** the guest polls the interrupt interface; no
  kernel image takes the exception and wakes a driver thread, so rule 2 is
  unmeasured, and no message-signalled interrupt has been delivered to a
  driver on a target.
- At 2594 (AH-030, landed at 2585), §18.3: the hosted port has translation
  hardware that a kernel must invalidate itself. A `HostedTranslationUnit`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/KernelTranslation.swift:98`)
  caches per CPU by identifier and page and drops nothing until
  `invalidateLocal` (`:222`), `invalidateBroadcast` (`:251`, absent on a
  unit made without it, the case where "IPIs otherwise" applies) or a
  flushing `install` (`:196`); `staleTranslationCount` (`:358`) is what a
  test of a shootdown asserts on. Its tests run kcore's
  `ContextIDGenerations` over a unit with few identifiers
  (`Tests/TarwinArchHostedMachineTests/KernelTranslationTests.swift:229`).
  **Gap:** no source outside `tarwin-arch-hosted` uses the unit (searched
  for `HostedTranslationUnit`): the hosted kernel still runs on
  `HostedAddressSpace`, which invalidates for its caller (AH-010), so
  `tarwin-mm`'s revocation path has run against no translation cache
  that can go stale, hosted or real, and the gap above (no scheduler
  calls a switch, nothing advances or acknowledges an epoch) stands.

- Re-read clause by clause, caller by caller, at 2750 (every search below
  is over the sources, not the tests, of `tessera-packages/tarwin` and
  `tessera-packages/tessera/build`). What the earlier entries did not say:
  - §18.1, x64 row ("Interrupt remapping is mandatory: devices cannot
    target arbitrary vectors") and §18.2 rule 3 ("remapped by the IOMMU").
    **Gap: no IOMMU backend remaps interrupts.** The encodings exist in the
    architecture package: the remappable IOAPIC entry, the VT-d
    interrupt-remapping table entry and its writer
    (`tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift:191`,
    `:216`, `:276`, `x64WriteInterruptRemappingEntry`). The writer has no
    caller outside its own file (its header: "interrupt-remapping
    invalidation and CPU placement remain composition work"), and none of
    `tarwin-device/Sources/TarwinDevice/Vtd.swift`, `VtdScalable.swift`,
    `AmdVi.swift`, `AmdViShared.swift` or `RiscvIommu.swift` installs an
    interrupt-remapping table, a device-table interrupt table or MSI page
    tables (searched for `IRTA`, `interruptRemap`, `IntTab`, `msi`; the
    start of each VT-d unit takes over no interrupt remapping firmware
    left, `Vtd.swift:183` and `VtdScalable.swift:147`, and installs none;
    §19.4 already records it for AMD-Vi). The
    admission rule that every device be interrupt-remapped is
    `tarwin-security/Sources/TarwinSecurity/IommuSecurity.swift:46`, a
    predicate over a flag its caller supplies. On aarch64 the equivalent
    is the ITS device and collection tables (AA-049, above).
    **At 7774 (DV-112):** the VT-d backend now has the table:
    `VtdInterruptRemapping`
    (`tarwin-device/Sources/TarwinDevice/VtdInterrupts.swift`) starts
    remapping for x2APIC destinations over a cleared table, installs
    source-verified entries, retargets and retires them through the
    invalidation queue and gives the remappable message to program;
    `VtdInterruptTests` (14 run here, passed) hold it to an independent
    model of the unit's request handling. **Gaps that stand:** nothing
    outside the tests calls it (no x64 `DeviceInterruptHardware` exists,
    and `x64WriteInterruptRemappingEntry` still has no caller), AMD-Vi
    and the RISC-V IOMMU install no interrupt tables, and nothing has
    run against an emulated or physical unit.
  - §18.1, rv64 row: the IMSIC interrupt-file and APLIC register model is
    `tarwin-arch-rv64/Sources/TarwinArchRv64/AIA.swift` (`RvIMSIC`, `:5`;
    `RvAPLICRegister`, `:113`; MSI delivery mode `RvAPLICDomainConfig`,
    `:161`), and a wired source delivered as an MSI is
    `WiredMSI.swift:4` (`RvWiredMSI`). **Gap:** `RvWiredMSI` is named by
    no other source, so no wired interrupt is routed through an APLIC by
    anything but its tests; the interrupt files are driven on a target
    only by the IPI probe (AR-054, below).
  - §18.1, aarch64 row ("pseudo-NMI for the watchdog and profiling"):
    `ArmGICCPUInterface.initializeForTarwin(policy:)`
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:581`)
    is called by the on-target probes only (`tests/IPIProbe`, `LPIProbe`,
    `PreemptionProbe`, the two `tarwin-sched` aarch64 scheduling probes);
    `tessera/build/tarwin-kernel` enables no interrupt source
    (`Sources/TarwinKernel/ArchAarch64.swift:217`), so neither the
    watchdog (§30.2) nor a profiling interrupt (§28.3) is delivered as a
    pseudo-NMI in the linked kernel. GICv4.1 is on the hypervisor's side
    (`tarwin-hv/Sources/TarwinHV/GICv4.swift`, see §23).
  - §18.3 ("`invlpgb` and `tlbsync` on x64 CPUs that support them,
    `sinval.vma` with Svinval on rv64"): x64 operands and execution
    `tarwin-arch-x64/Sources/TarwinArchX64/Invalidation.swift:68`,
    `ArchitecturalPrimitives.swift:291`, `:295` over
    `TarwinArchX64Asm/Entry.S:1988`, `:1997` (the `Entry.S:1444` cited
    above was the line at 2180); rv64
    `tarwin-arch-rv64/Sources/TarwinArchRv64/ArchitecturalPrimitives.swift:287`
    (`invalidateRv64LeafTranslation`: `sinval.vma` for a leaf,
    `sfence.vma` for a whole address space, which Svinval does not cover,
    `:203`). **Gap, unchanged:** the three live-edit sequences
    (`ArmLiveEditSequence`, `X64LiveEditSequence`, `RvLiveEditSequence`,
    each port's `LiveTableEdit.swift`) are named by no source outside their
    architecture package, so `tarwin-mm` revokes through none of them,
    and "IPIs otherwise" has run only in the probes above.
  - §18.4 had no entry for the three targets. "Exception entry saves the
    interrupted context, applies the CPU's speculative-execution
    mitigations for the transition (section 25.8), and dispatches": the
    entry assembly saves the frame and runs the mitigation before the
    first indirect branch or return of the entry
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:1387`, the
    per-CPU branch-history form; `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:1377`,
    user to kernel only; `tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:94`,
    `:593`, AR-056), then calls a dispatch symbol. The classification is
    one pure function a port: `armExceptionDisposition`
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ExceptionDispatch.swift:86`),
    `x64ExceptionDisposition` (`tarwin-arch-x64/…/ExceptionDispatch.swift:103`),
    `rvExceptionDisposition` (`tarwin-arch-rv64/…/ExceptionDispatch.swift:68`),
    each returning system call, interrupt, machine check, `copyFixup`
    (the expected fault of a copy routine, §10.3), a user fault of a
    stated kind, or `kernelPanic`. The linked kernel defines the dispatch
    symbols
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:221`,
    `ArchX64.swift:227`, `ArchRv64.swift:141`) and resumes a `copyFixup`.
    **Gaps:** (a) "User faults follow section 11.4": the user-fault kinds
    (`ArmUserExceptionKind`, `X64UserExceptionKind`, `RvUserExceptionKind`)
    are named by no source outside the three `ExceptionDispatch.swift`
    files, so nothing turns one into the exception delivery of §11.4;
    the kernel halts on it, which no user thread can yet reach. (b)
    "Kernel faults are … panics (section 30)": on `kernelPanic`, and on
    every other disposition but `copyFixup`, the three dispatch functions
    call `archHalt()`; `tarwin-panic` is not entered, so a kernel fault in
    the linked image stops the processor without a panic record, a stop
    of the other CPUs or a reboot (§30.1; the panic path's own evidence is
    the live probe of §30). (c) the interrupt and machine-check
    dispositions halt as well: no handler of §18.2 or §18.5 is behind
    them.
  - §18.5 ("Correctable memory errors are counted per page; a page whose
    count crosses a threshold is retired"): the counters and threshold are
    `MonitoredPageArena` (`tarwin-mm/Sources/TarwinMM/PageHealth.swift:12`).
    **Gap:** its one user is the read-queue pin pool
    (`tarwin-mm/Sources/TarwinMM/ReadQueuePins.swift:20`, `:71`, `:87`),
    which answers every uncorrectable error as kernel memory
    (`{ _ in .kernelOrUnknown }`, `:88`); the page allocator the memory
    stage starts is not a monitored arena, nothing calls `corrected(at:)`
    or `uncorrectable(at:)` on the pool outside tests, and the three
    architecture classifiers above produce actions no source reads. So no
    page of a running kernel is counted or retired.
  - §18.5 ("the crash handler records a crash report for it (section
    28.4) whose cause is `MemoryError` and which names the retired
    page", TW-027). **Gap: the crash report cannot say either.** The
    report's fixed header
    (`tarwin-trace/Sources/TarwinTrace/CrashReport.swift:120`) carries a
    32-bit LibTessera fault reason, the fault address, process and
    thread; no source outside the architecture packages defines a
    `MemoryError` cause (searched for `memoryError`: only the kernel
    panic cause `uncorrectableMemoryError`,
    `tarwin-panic/Sources/TarwinPanic/PanicCause.swift:14`), and the
    format has no field for a physical page. The kernel-memory half
    ("in kernel memory it panics") has its panic cause and diagnostic
    (`tarwin-trace/Sources/TarwinTrace/Diagnostics.swift:50`), reached
    by no machine-check handler (gap (c) of §18.4).

- Re-read clause by clause, caller by caller, at 5046 (searches as at
  2750: the sources, not the tests or the on-target probes, of
  `tessera-packages/tarwin` and `tessera-packages/tessera/build`). No
  test was run in this round. What changed since 2750, and what did
  not:
  - §18.4 ("Kernel faults are either expected faults in copy routines
    (section 10.3) or panics (section 30)"). **Gap (b) of 2750 is
    closed in the linked kernel.** The three dispatch functions
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:196`,
    `ArchX64.swift:229`, `ArchRv64.swift:144`) resume a `copyFixup` and
    hand every other disposition to `panicOnKernelFault`
    (`Panic.swift:326`), which enters `tarwinPanic` with the cause
    `kernelFault`, the program counter, the fault address and the
    syndrome, and the trap frame as its context; `archHalt()` is left
    for a frame or a copy-fault table the dispatch cannot read. The
    panic's own evidence is in section 30. **What stands:** the
    interrupt, system-call, machine-check and user-fault dispositions
    take that same path, so each is reported as a kernel fault: the
    composition enables no interrupt source and has no user thread
    (the comment at `ArchX64.swift:226`, `ArchRv64.swift:141`), and
    gaps (a) and (c) of 2750 are unchanged (the user-fault kinds are
    still named by no source outside the three `ExceptionDispatch.swift`
    files; section 11.4 has the delivery side). The panic asks no other
    processor to stop (`Panic.swift:255`, "No other processor is
    started by this composition"), so the stop IPI of §18.3 has no
    caller there either.
  - §18.2 rule 1, in the native device space (DV-099, the change
    recorded in section 19.2; not in this entry before).
    `KernelDeviceSpace.deliver(route:acknowledgeAndMask:notify:)`
    (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:1188`)
    is "the kernel's handler": it acknowledges and masks, moves the
    interrupt's one atomic state from armed to delivered, raises
    `signaled` on the `Interrupt` object and hands the object to
    `notify`; it takes no lock and its work does not depend on the
    number of interrupts. `complete` (`:1149`) is `Interrupt.complete`:
    it clears the signal, arms the state and calls the hardware's
    `unmask`, and `KernelDeviceContext` reaches it from a handle name
    (`KernelDeviceInterrupts.swift:174`). **Gaps:** (1) `deliver` is
    called by the package's tests only
    (`kernel/Tests/TarwinDeviceKernelTests/Host.swift:244`,
    `InterruptTests.swift:222`); no interrupt entry of an architecture
    package or of a kernel composition calls it, since none takes a
    device interrupt (above). (2) The `notify` that "wakes its waiters
    and posts to the port a driver bound with `Object.waitAsync`" is
    supplied by the tests, which read the object's signals; no source
    joins it to the observers of `TarwinIPCKernel` (section 9), so no
    interrupt has posted a packet to a port through this path. (3)
    Rule 2 (5 µs) is unmeasured, as before.
  - §18.2 rule 1, two mechanisms. The older one is still on main:
    `PortInterrupt` and `BoundDriverInterrupt`
    (`tarwin-device/Sources/TarwinDevice/PortInterrupt.swift:7`,
    `InterruptCall.swift:9`) fix a port and a key in the kernel when
    the interrupt object is made and post a packet of their own kind
    (`PortInterrupt.swift:25`, `kind: 11`). It is what
    `device.interrupts` of the conformance guest
    (`conformance/guest/Sources/GuestCases/Devices.swift:948`, `:1245`)
    and the virtio qtest tool run, and it has no caller in the native
    kernel packages. No system call gives it its port: `DeviceSlot.interrupts`
    and `allocateVectors` return handles and take none. The native
    device space instead raises the object's signal (DV-099 item 1: "No
    separate bind call exists in the ABI, and §18.2 rule 1's port
    completion is the wait-async packet"). The specification said only
    "posts a completion to the port the driver bound it to". **Corrected
    at 5046 (TW-045):** rule 1 now says that the handler asserts
    `SIGNALED`, that the binding is `Object.waitAsync` on the `Interrupt`
    handle and the completion its `Signal` completion, and that
    `Interrupt.complete` clears the signal and unmasks. **Gap this
    leaves:** the one on-target evidence of rule 1 (`device.interrupts`,
    aarch64) exercises the mechanism the rule no longer describes; the
    mechanism it describes has host tests only.
  - §18.2 rule 3 ("allocated per `DeviceSlot`, routed to the CPUs on
    which the driver's threads run, and remapped by the IOMMU"). The
    `allocate` closure that 2449 found unimplemented now has a native
    implementation: `KernelDeviceContext.withLockedVectorAllocation`
    (`KernelDeviceInterrupts.swift:87`) calls
    `KernelDeviceSpace.allocateVectors` (`KernelDeviceSpace.swift:1019`),
    which makes the vector objects in the slot's fixed run and asks the
    composition's `DeviceInterruptHardware.allocateVectors`
    (`DeviceInterrupts.swift:41`) to "route them toward the driver
    process's CPUs, install their interrupt-remapping entries for the
    lease's group and epoch, and leave them masked"; a failed copy of
    the names gives the vectors back. So allocation per slot is
    implemented and the other two obligations are the hardware's.
    **Gap:** the conformers of `DeviceInterruptHardware` are
    `NoDeviceInterrupts` (`:58`), which allocates nothing, and the test
    board (`kernel/Tests/TarwinDeviceKernelTests/Board.swift:381`). No
    source implements it over a GIC ITS, an IOAPIC with a remapping
    table or an IMSIC, the protocol's `allocateVectors` takes no CPU and
    nothing tells its implementer where the driver's threads run, and no
    IOMMU backend remaps interrupts (next item). The hosted machine's
    `allocateMessageVectors`, `signalMessage` and `routeMessageVector`
    (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/MessageVectors.swift:50`,
    `:124`, `:138`) are still called by nothing outside
    `tarwin-arch-hosted`.
  - §18.1, x64 row, and rule 3's remapping: unchanged.
    `x64WriteInterruptRemappingEntry`
    (`tarwin-arch-x64/Sources/TarwinArchX64/InterruptControllers.swift:276`)
    has no caller; the same searches of `tarwin-device` (`IRTA`,
    `interruptRemap`, `IntTab`, MSI page tables) find nothing but the
    admission predicate
    (`tarwin-security/Sources/TarwinSecurity/IommuSecurity.swift:53`).
  - §18.1, rv64 and aarch64 rows: unchanged. `RvWiredMSI`
    (`tarwin-arch-rv64/Sources/TarwinArchRv64/WiredMSI.swift:4`) is
    named by no other source; `ArmGICCPUInterface.initializeForTarwin`
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ArchitecturalPrimitives.swift:581`)
    is called by the on-target probes only, so no composition delivers
    the watchdog or a profiling interrupt as a pseudo-NMI (the policy is
    `GICPriority.swift:73`, `:144`; the `:63` cited above was the line
    at 2180).
  - §18.3: unchanged. The live-edit sequences
    (`ArmLiveEditSequence`, `X64LiveEditSequence`, `RvLiveEditSequence`)
    are named by no source outside their architecture package; the
    identifier switches (`switchArmUserRoot` with `armAssignASID`,
    `switchX64UserRoot`, `switchRv64UserRoot`) and the kernel IPI
    senders (`armSendKernelIPI`, `x64SendKernelIPI`, `x64BroadcastStop`,
    `rvSendKernelIPI`) are called by nothing outside their package and
    the probes; kcore's `RemoteCall` queue and `ContextIDGenerations`
    are named, outside kcore, by the three ports' `AddressSpaceID.swift`
    and the hosted machine's `Machine.swift` only; and `HostedTranslationUnit` (now
    `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/KernelTranslation.swift:349`,
    with `install` at `:501`, `invalidateLocal` at `:527`,
    `invalidateBroadcast` at `:556` and `staleTranslationCount` at
    `:700`) is still used by nothing outside `tarwin-arch-hosted`. So
    rescheduling, remote calls, stopping CPUs, shootdown and switches
    without a flush have run in the probes cited above and in no
    kernel, as section 12 records for the scheduler itself.
  - §18.5: unchanged. `MonitoredPageArena`
    (`tarwin-mm/Sources/TarwinMM/PageHealth.swift:12`) is held only by
    the read-queue pin pool (`ReadQueuePins.swift:22`, with
    `corrected(at:)` at `:86` and `uncorrectable(at:)` answered
    `.kernelOrUnknown` at `:102`); the three architecture classifiers
    (`armMemoryErrorAction`, `RAS.swift:290`; `x64MemoryErrorAction`,
    `CorrectedMemory.swift:143`; `rvMemoryErrorAction`,
    `MemoryError.swift:64`) and `terminateUserMappings` are read by no
    source outside the file that defines each; the crash report's
    header (`tarwin-trace/Sources/TarwinTrace/CrashReport.swift:120`)
    still has no `MemoryError` cause and no field for a retired page
    (TW-027); and the hosted machine's `takeException`,
    `injectMemoryError`, `resolveMemoryError` and `retirePage`
    (`Exceptions.swift:170`, `MemoryErrors.swift:362`, `:418`, `:433`)
    are called by nothing outside `tarwin-arch-hosted`. The
    machine-check disposition of the linked kernel is now a
    `kernelFault` panic, not the `uncorrectableMemoryError` panic
    (`tarwin-panic/Sources/TarwinPanic/PanicCause.swift:234`) that "in
    kernel memory it panics" has a cause for: nothing reads the error
    record to tell a memory error from another machine check.
- §18.1 in the linked kernel at 5274 (IM-028, IM-029; read at 5284,
  not run). The entry of 5046 said the linked kernel has "no machine
  that supplies its interrupt hardware"; for the processor's own timer
  it now has one.
  - aarch64: the GICv3 distributor and redistributors are found in the
    device tree by the compatible string `arm,gic-v3`
    (`interruptControllerRegisters`,
    `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:205`),
    mapped with device attributes below the end of the allocator range
    (`mapDeviceRegisters`, `DeviceMemory.swift:73`), and brought up
    through `tarwin-arch-aarch64`'s `ArmGICDistributorMMIO`,
    `ArmGICRedistributorMMIO` and `ArmGICCPUInterface` with the
    pseudo-NMI priority policy (`archStartTimer`, `:263`); interrupt 26
    is acknowledged and finished in the dispatch (`:398`). x64: the
    local APIC in x2APIC mode with every local input but the timer
    masked (`ArchX64.swift:268`), vector 32. rv64: the supervisor timer
    interrupt enabled in `sie` (`ArchRv64.swift:155`); a hart's timer
    does not pass through the IMSIC, so no AIA code is involved.
  - **Gaps (§18.1):** the timer is the one interrupt each composition
    enables, and any other interrupt is a kernel fault
    (`ArchAarch64.swift:365`, "The one interrupt this composition
    enables"). So no ITS or LPI on aarch64, no IOAPIC and no interrupt
    remapping on x64, no IMSIC or APLIC on rv64 is programmed by a
    linked kernel, and the pseudo-NMI policy is installed with nothing
    that raises one (§30's watchdog gap). The remapping gap of 2750 and
    5046 stands.
  - **Gap (§5.2, "ACPI 6.4 or later on UEFI systems; device tree ...
    otherwise"):** the aarch64 composition finds its interrupt
    controller only in a device tree (`deviceTree`,
    `DeviceMemory.swift:48`, needs `info.deviceTree`); it reads no MADT.
    An aarch64 machine described by ACPI is refused at the scheduler
    stage. The staged boots hand it QEMU's own tree (IM-030). The tree
    walk also takes a controller only at depth one below the root, the
    place QEMU's `virt` puts it.
  - §18.2 to §18.5: unchanged. No `Interrupt` object exists in the
    linked kernel and no device interrupt is enabled, so the delivery
    of §18.2 rule 1 (TW-045) still runs on no target; §18.3: one
    processor, no IPI.
  - §18.4 ("Exception entry saves the interrupted context ... and
    dispatches"): the three dispatches now return from one interrupt
    kind and run thread work on the way out (`tarwin_aarch64_thread_work`,
    `ArchAarch64.swift:360`; `ArchRv64.swift:182`; `ArchX64.swift:313`
    calls `runThreadWork`), the first preemption point of a linked
    kernel (§12).

- Folded at 8116 (DV-113 and DV-114, the changes of 7945 and 8057;
  read, tests run). §18.1 ("Interrupt remapping is mandatory: devices
  cannot target arbitrary vectors") and §18.2 rule 3 ("remapped by the
  IOMMU") now have the AMD backend beside the Intel one of DV-112:
  `AmdViInterruptTable`
  (`tarwin-device/Sources/TarwinDevice/AmdViInterrupts.swift:67`;
  `attach` `:99`, `detach` `:123`) is the per-device interrupt table of
  an `AmdViUnit`, and `AmdViUnit.start` now writes every device entry's
  interrupt word as valid and blocking, so a device raises nothing
  until a table is attached (before 7945 the word was zero, which the
  unit forwards unchecked). A unit that does not report 128-bit entries
  with 32-bit destinations (`interruptRemapping`, `AmdVi.swift:149`,
  `:221`) gets no table and its devices stay blocked.
  `firmwareVtdInterruptSource` (`Dmar.swift:20`) and
  `firmwareAmdViInterruptSource` (`Ivrs.swift:29`) read from DMAR and
  IVRS the identifier under which an I/O APIC or a timer block raises
  its requests (`FirmwareInterruptSource`, `Ivrs.swift:18`); a source
  named twice or by none is refused, and the IVRS pass-through settings
  are not honoured. Tests `tests/TarwinDeviceTests/AmdViInterrupts.swift`,
  `Dmar.swift`, `Ivrs.swift`, run here (see the header).
  **Gaps that stand:** nothing outside `tarwin-device` names
  `AmdViInterruptTable`, `VtdInterruptRemapping`,
  `firmwareVtdInterruptSource` or `firmwareAmdViInterruptSource`: no
  linked kernel starts a unit, attaches a table or programs an I/O APIC
  entry through one, so on x64 the "mandatory" of §18.1 is a mechanism
  with host evidence only. No table is exercised against an emulated or
  real IOMMU.

### §19 Device access and the kernel side of DeviceKit — Partial

- §19.1: hardware registry and unplug
  `tarwin-device/Sources/TarwinDevice/HardwareRegistry.swift`, over caller
  storage with indexed lookups (DV-091). ACPI namespace enumeration by an AML
  interpreter checked against ACPICA
  `tarwin-device/Sources/TarwinFirmware/AcpiDevices.swift` (`devices`),
  `AcpiNamespace.swift` (`load`) (DV-085, DV-086); PCI wired-interrupt
  routing from `_PRT` `AcpiRouting.swift` (DV-090); device tree
  `FirmwareMmio.swift`. The inventory itself is composed by
  `enumerateMachine` `tarwin-device/Sources/TarwinFirmware/MachineInventory.swift`
  from the firmware devices, the ECAM walk of every host bridge, per-function
  BAR, power and ACS evidence `PciEvidence.swift` (`probePciFunction`,
  `pciIsolationGroups`) and `_PRT` routing, into the snapshot
  `HardwareRegistry.stage` takes (DV-093); tests
  `tests/TarwinDeviceTests/MachineInventory.swift`. **Gap:** no booted kernel
  image calls it yet (it needs the kernel's ECAM mapping and the security
  owner's device salt); ACS and BAR behaviour is checked against a simulated
  configuration space, not hardware; disabled interrupt link devices are programmed (DV-094)
  against fixture firmware only; `TarwinFirmware` uses allocating containers and is not held to
  the allocation-disabled compile (DV-092).
- §19.1 registry record, read at 2449: `HardwareDevice`
  (`HardwareRegistry.swift:57`) carries identity, class, parent, IOMMU
  group, register apertures, wired interrupt count, power states and wake
  capability; `RegistryEvent` distinguishes orderly from surprise removal
  and `change(deviceRoot:after:)` refuses a reader without `DeviceRoot`.
- §19.2: write filter `PciConfigWriteFilter.swift:13`; power and reset
  `PowerReset.swift:6`; firmware calls `FirmwareCall.swift:6`. Every row of
  the table has a call provider: `MmioCalls.swift` (`mmioRanges`, `map`),
  `Interrupts.swift` (`interrupts`, `allocateVectors`), `DomainCall.swift`
  (`iommuDomain`), `ConfigCalls.swift`, `PowerReset.swift`
  (`DevicePowerCall`, `DeviceResetCall`), `FirmwareCall.swift`.
  **Gap, read at 2449:** each provider ends at a context protocol
  (`MmioCallContext`, `InterruptsCallContext`, `SlotDomainCallContext`,
  `SlotConfigContext`, `SlotPowerContext`, `SlotResetContext`,
  `FirmwareCallContext`, `DmaCreateContext`, `DoorbellCallContext`) and at
  hardware protocols (`DevicePowerHardware`, `DeviceResetHardware`,
  `DmaCallPlatform`) that only host tests implement, so no slot operation
  reaches a device in a kernel. The same holds for the register and table
  memory of the four IOMMU backends (`VtdRegisters`, `VtdTableMemory`,
  `Smmuv3Registers`, `Smmuv3Memory`, `AmdViRegisters`, `AmdViMemory`,
  `RiscvIommuRegisters`, `RiscvIommuMemory`): §19.4 rule 1 has not run
  against an IOMMU, emulated or real, outside the cold-machine SMMUv3
  fence of the W1 bootstrap (`VirtBootFence.swift`).
  Narrowed by DV-096: `tarwin-device/kernel` (`TarwinDeviceKernel`) holds
  the native kernel's `DeviceSlot` objects
  (`Sources/TarwinDeviceKernel/KernelDeviceSpace.swift`) and
  `KernelDeviceContext` (`KernelDeviceContext.swift`) conforms to
  `SlotConfigContext`, `SlotPowerContext` and `SlotResetContext` over the
  real `KernelCallContext`, so `configRead`, `configWrite`, `setPowerState`
  and `reset` run from a handle name to the composition's hardware, and
  closing the handle or the driver's death revokes the group in the
  mandatory order (`kernel/Tests/TarwinDeviceKernelTests/DeviceSpaceTests.swift`).
  Narrowed by DV-097: the slot object carries its `MmioRange` objects and
  `KernelDeviceContext` conforms to `MmioCallContext`, so `mmioRanges` and
  `MmioRange.map` run from a handle name to the composition's
  `DeviceCallMachine.mapRegisters`
  (`kernel/Tests/TarwinDeviceKernelTests/MmioRangeTests.swift`).
  Narrowed by DV-098: the slot object carries its `IommuDomain` and the
  space pools `DmaBuffer` objects; `KernelDeviceContext` conforms to
  `SlotDomainCallContext` and `DmaCreateContext`, so
  `DeviceSlot.iommuDomain` and `DmaBuffer.create` run from a handle name to
  the composition's `DeviceDmaHardware`, and closing a buffer or revoking
  the group retires the mappings before unpinning and before reset
  (`kernel/Tests/TarwinDeviceKernelTests/DmaTests.swift`). The model
  behind those tests is the test board's, not an IOMMU.
  Narrowed by DV-107: `IommuDma`
  (`kernel/Sources/TarwinDeviceKernel/IommuDma.swift`) is a
  `DeviceDmaHardware` over any of the four backends through
  `DmaTranslation` (`Sources/TarwinDevice/DmaTranslation.swift`), with
  `IommuDomains` holding a domain per group and `IommuTeardown` blocking
  the group's requesters after reset. The device calls now run over the
  kernel's RISC-V IOMMU driver against an emulated unit, and what a device
  reaches is read from that unit's walk
  (`kernel/Tests/TarwinDeviceKernelTests/IommuDmaTests.swift`); each
  backend's adapter is checked against its own emulated walk
  (`testServesTheKernelDmaPathAsATranslation` in
  `tests/TarwinDeviceTests/{Smmuv3,VtdScalable,AmdVi,RiscvIommu}.swift`).
  Still open here: `DmaMemoryPins`, the boundary to `tarwin-mm`, has no
  conformer outside tests; legacy-mode VT-d (`VtdDomain`) has no
  `DmaTranslation` adapter; and no kernel composes any of it.
  Narrowed by DV-099: the slot carries its `Interrupt` objects;
  `KernelDeviceContext` conforms to `InterruptsCallContext` and
  `InterruptCallContext`, so `DeviceSlot.interrupts`,
  `DeviceSlot.allocateVectors` and `Interrupt.complete` run from a handle
  name to the composition's `DeviceInterruptHardware`, and
  `KernelDeviceSpace.deliver` is the lock-free entry the interrupt handler
  calls (`kernel/Tests/TarwinDeviceKernelTests/InterruptTests.swift`). The
  port packet of §18.2 rule 1 is not exercised: the tests read the
  object's signals. (Corrected at 4111: the sentence said no kernel
  implements `Object.waitAsync`; since 4047 `TarwinIPCKernel` has the
  observers, section 9, and no test joins them to an `Interrupt`.)
  Narrowed by DV-100 (the change of 4490, folded at 4581):
  `KernelDeviceContext` conforms to `FirmwareCallContext`
  (`kernel/Sources/TarwinDeviceKernel/KernelDeviceFirmware.swift:47`),
  so `DeviceSlot.firmwareCall` runs from a handle name to the
  composition's `DeviceFirmwareHardware` (`:11`). The call is admitted
  under the device lock, the input words are copied with no lock held,
  and it is admitted again under the hold that covers the invocation,
  so a slot revoked, a device removed or a reset begun during the copy
  does not reach firmware; a pending reset or power transition answers
  `Busy`. `kernel/Tests/TarwinDeviceKernelTests/FirmwareTests.swift`
  (run here at 4581, 9 passed). The only `DeviceFirmwareHardware` other
  than `NoDeviceFirmware`, whose devices have no services, is the test
  board's (`Tests/TarwinDeviceKernelTests/Board.swift:358`): no source
  builds a service table from ACPI methods or SCMI messages, which is
  what the row of §19.2 names.
  Narrowed by GP-052 (the change of 4533): `KernelGpuDoorbellContext`
  conforms to `DoorbellCallContext`
  (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDoorbellContext.swift:38`;
  section 22.3).
  Narrowed by DV-101 (the change of 4957, folded at 5046; read, tests
  not run): `KernelDeviceContext` conforms to `DoorbellCallContext`
  (`kernel/Sources/TarwinDeviceKernel/KernelDeviceDoorbells.swift:12`),
  so `MmioRange.grantDoorbell` runs from two handle names to the
  composition's `DeviceDoorbellHardware`
  (`kernel/Sources/TarwinDeviceKernel/DeviceDoorbells.swift:7`:
  `designates`, `install`, `unmap`), with the grant records in
  `KernelDeviceSpace`: made under the device lock, one client a page
  until the lease ends, and removed in the registry's `revokeMaps` step
  before the group is reset
  (`kernel/Tests/TarwinDeviceKernelTests/DoorbellTests.swift`, seven
  tests). The conformers of `DeviceDoorbellHardware` are
  `NoDeviceDoorbells` (`:30`), which grants nothing, and the test board
  (`Tests/TarwinDeviceKernelTests/Board.swift:324`). **Two providers:**
  `MmioRange.grantDoorbell` now has two native contexts,
  this one and `KernelGpuDoorbellContext` of `tarwin-gpu` (GP-052,
  above and section 22.3), each with grant records of its own (in
  `KernelDeviceSpace` here, in `KernelDoorbellSpace` there); no
  composition registers either, and a kernel that registered both
  would keep two records of who holds a page.
  Still open: the hardware behind
  `DeviceCallMachine` (`configSpace`, `controlHardware`, `mapRegisters`,
  `teardown`, `isolate`, `interrupts`) is supplied only by the package's tests (`dma` and the
  requester half of `isolate` and `teardown` have `IommuDma`, `IommuDomains.attach` and
  `IommuTeardown` since DV-107, over memory pins only tests supply); no linked kernel
  constructs the space; and no system call creates a slot (open
  question 14).
- §19.3: cache policies `kcore/Sources/KCore/CachePolicy.swift:7`.
- §19.4: random IOVA and invalidation before reuse
  `tarwin-device/Sources/TarwinDevice/Dma.swift:9`; peer DMA `PeerDma.swift:15`;
  Intel VT-d tables. SMMUv3 `Smmuv3.swift`, RISC-V IOMMU `RiscvIommu.swift`,
  AMD-Vi `AmdVi.swift` and `Ivrs.swift` (DV-088), with v2 tables and
  PASID process contexts in `AmdViShared.swift` (DV-089). **Gap:** no
  backend services device page requests (PRI), so a shared process page
  must be pinned; AMD-Vi interrupt remapping is not implemented; the
  AMD-Vi bit layouts are unverified against hardware.
- §19.3: `mapSlotRegisters` (`Slot.swift:89`) refuses a range outside the
  slot's aperture, write-combining for anything but an aperture marked as
  a frame buffer, and hands the mapping to a closure that must map it
  non-executable.
- §19.5: see §37 A.4; the idle declaration that gates notifications is
  `tarwin-ipc/Sources/TarwinIPC/RingEndpoint.swift:53`. §19.6: the ordered
  stop (keep requests, quiesce interrupts, revoke MMIO, retire DMA, reset),
  resume (replay block requests, resume network queues, signal `OVERRUN`)
  and removal (`DeviceRemoved`) are `DeviceRestartCoordinator`
  (`tarwin-device/Sources/TarwinDevice/DriverRestart.swift:134`) with the
  budgets of rule 6 at line 67; backoff
  `tarwin-device/Sources/TarwinDeviceKit/RestartBudget.swift:20`; replay
  `tarwin-block/Sources/TarwinBlock/PortBlockQueue.swift:131`; lost
  transmissions `tarwin-net/Sources/TarwinNet/InterfaceTx.swift:53`.
  **Gap, read at 2449:** `DriverRestartPlatform` has no conformer outside
  `tarwin-device/tests/TarwinDeviceTests/DriverRestart.swift`, so nothing
  joins the coordinator to the block queue's replay or the network
  queues, and the restart times (500 ms and 1 s) are unmeasured.
  Since then `KernelDeviceRestarts` (DV-102) runs the coordinator in the
  native kernel's device space and
  `tarwin-device/restart-paths/Sources/TarwinDeviceRestartPaths/Hardware.swift`
  (DV-104) joins it to `PortBlockQueue`, `InterfaceTxQueue` and
  `InterfaceRxQueue`. Still open: no linked kernel composes them, and the
  restart times are unmeasured on hardware.
- At 2467: `drivers/ps2` drives the 8042 controller and translates PS/2
  keyboards and mice to HID (decisions PD-024, PD-025). It reaches the
  controller through `PS2PortBackend`
  (`drivers/ps2/Sources/PS2Input/Controller.swift:14`), byte loads and
  stores on x64 I/O ports. **Gap:** nothing conforms to that protocol
  outside the package's tests, and the specification gives a driver no way
  to hold an I/O port: §19.2's `DeviceSlot` operations are MMIO ranges,
  interrupts, the IOMMU domain, configuration space, power, reset and
  firmware calls. The firmware inventory does read the ranges
  (`tarwin-device/Sources/TarwinFirmware/AcpiResources.swift:33`), and
  the x64 task state segment is written with its I/O map base at the
  segment's end, that is with no permission bitmap
  (`tarwin-arch-x64/Sources/TarwinArchX64/Segmentation.swift:62`), so
  user mode can reach no port. See open question 8.
- User-space USB (DeviceKit.md section 10.2), at 2443: `drivers/usb`
  holds the xHCI driver and USB core (`Sources/UsbHost`), with alternate
  settings (`Interfaces.swift`) and isochronous transfers
  (`Isochronous.swift`), and the `UsbDevice` family for class drivers in
  other processes over an A.4 ring pair (`Sources/UsbDeviceRing`). Its
  README lists what it does not do: bulk streams and link power management
  (U1/U2, L1). Evidence is QEMU's xHCI model under qtest
  (`tests/UsbHostTests/ControllerTests.swift`), not hardware.
  At 2456 (DeviceKit.md section 16, decisions PD-022 and PD-023):
  `drivers/usb/Sources/UsbHost/Power.swift:70` suspends one device to U3
  with remote wakeup, a hub only after everything below it, and `:267`
  (`suspendController(wake:)`) puts the controller to sleep with its root
  ports armed and brings it back, from reset when it lost its state
  (`tests/UsbHostTests/PowerTests.swift`, on QEMU's xHCI model).
  `XHCIHostDriver` calls both, from the `UsbHost` family and from the
  driver's `suspend` and `resume` (next entry). Gap: no system sleep
  sequence calls the driver's `suspend` yet (see §26.3).
- DeviceKit `Driver` conformers (DeviceKit.md section 8.2), at 2467: no
  driver in the tree conformed to `Driver` or took a `DriverContext`. The
  clocks now do: `drivers/rtc/Sources/RealTimeClockDriver/Driver.swift`
  (`RealTimeClockDeviceDriver`, decisions PD-026 and PD-027) probes,
  starts from its slot, registers the `RealTimeClock` family, services its
  interrupt, and answers stop, suspend, resume and removal
  (`tests/RealTimeClockDriverTests/DriverTests.swift`, on QEMU's PL031 and
  CMOS models). The keyboard controller does too:
  `drivers/ps2/Sources/PS2Input/Driver.swift` (`PS2ControllerDriver`,
  decision PD-028) publishes a child per device, registers the `Input`
  family (`drivers/input/Sources/HIDInput/Family.swift`) on it, takes both
  ports' interrupts, and maps suspend and resume onto the controller's
  wake arming (`tests/PS2InputTests/DriverTests.swift`, on QEMU's 8042).
  So does the xHCI controller:
  `drivers/usb/Sources/UsbHostDriver/Driver.swift` (`XHCIHostDriver`,
  decision PD-029) publishes device and interface nodes as the bus
  changes, registers `UsbHost`, `UsbDevice` and (for HID interfaces)
  `Input`, and maps `suspend` and `resume` onto `suspendController` and
  `resumeController`
  (`tests/UsbHostTests/DriverTests.swift`, on QEMU's xHCI).
  HID over I2C (DeviceKit.md 6.4, 13.2) is
  `drivers/i2c-hid/Sources/I2CHID/Driver.swift` (`I2CHIDDriver`, decisions
  PD-036 to PD-038): it connects to its provider's `I2C` family, registers
  `Input` on its own node, and sleeps and wakes the device
  (`tests/I2CHIDTests`, against the `I2CHIDSimulation` model). A device
  whose report descriptor is a sensor hub's gets `Sensors` (13.3) instead,
  through `drivers/hid-sensors` (`I2CHIDSensorDevice`, decision PD-071;
  `tests/I2CHIDTests/SensorHubTests.swift`); a hub on USB gets the same
  from the xHCI driver (`UsbHIDSensorDriver`, decision PD-072;
  `drivers/usb/tests/UsbHostTests/SensorHubTests.swift`). The `I2C` family is
  provided by `drivers/i2c-designware/Sources/DesignWareI2C/Driver.swift`
  (`DesignWareI2CDriver`, decisions PD-040 to PD-042), the DesignWare
  controller's driver, which registers an `I2CController` on the
  controller's node (`tests/DesignWareI2CTests`, against the
  `DesignWareI2CSimulation` register model, including the HID class driver
  through the controller). Gap: no other I2C controller has a driver,
  nothing has run against hardware or an emulator's model of the
  controller, nothing builds the `I2CScopedDevice` a device driver's
  `connect` should get, and `I2CHIDEnvironment` and
  `DesignWareI2CEnvironment` have no conformer outside the tests.
  The `GPIO` family (DeviceKit.md 10.3), through which such a device's
  interrupt line arrives, is `drivers/gpio/Sources/GPIOBus/GPIO.swift`
  (decision PD-043), provided by
  `drivers/gpio/Sources/PL061GPIO/Driver.swift` (`PL061Driver`, decision
  PD-044): a line's interrupt is an `InterruptSourceBackend` with the
  kernel's bind, mask and complete contract
  (`tests/PL061GPIOTests`, on the `PL061Simulation` model and on QEMU's
  PL061, with the model held to the emulator). Gap: no other GPIO
  controller has a driver (the DesignWare and Intel pad controllers that
  laptops' I2C devices use among them), nothing builds the `GPIOScopedLine` a
  device driver's `connect` should get, and `PL061Environment` has no
  conformer outside the tests. `I2CHIDDriver` takes its interrupt from
  the family when firmware wires it to a line (decision PD-048;
  `drivers/i2c-hid/Sources/I2CHID/Driver.swift`, `claim`), shown with the
  shipped PL061 driver between the two models
  (`drivers/i2c-hid/tests/I2CHIDTests/GPIOInterruptTests.swift`). What that environment needs from
  firmware the platform package describes (decision PD-039): the device's
  controller, address and speed, its GPIO interrupt, and the HID
  descriptor's register (`tests/PlatformDevicesTests/I2CDescriptionTests.swift`).
  Gap: `ClockSlot`, `PS2DriverEnvironment` and `UsbHostEnvironment`, which
  resolve the slot handle, have no conformer outside the tests, because
  the driver runtime that would supply them does not exist. The platform
  package is deliberately not a `Driver` (decision PD-030): the kernel
  registry owns firmware devices and their slots, and
  `PlatformInventory.bind` attaches the `dt.*` and `acpi.*` description to
  each registry node by stable identifier, withholding any description the
  record's resources contradict (`tests/PlatformDevicesTests/RegistryTests.swift`,
  in parity with `TarwinFirmware` on QEMU's PC and Q35 namespaces and on a
  built tree). Gap: nothing calls `bind`, because no DeviceKit manager
  package exists; `TarwinFirmware`'s device-tree inventory refuses the
  trees QEMU generates for the Arm and RISC-V `virt` boards, so those two
  parity tests skip until it accepts them (not this area's). Hot-plug on
  ACPI machines is followed from firmware's own `Notify`
  (`drivers/platform/Sources/PlatformDevices/ACPIChanges.swift`,
  `ACPIPlatform`, decision PD-034): a device or bus check re-enumerates the
  notified subtree and reports arrivals, removals and changed descriptions;
  eject requests and `_EJ0` are carried through
  (`tests/PlatformDevicesTests/HotPlugTests.swift`). The interpreter loads
  tables at run time, reads data table regions and bank fields, and agrees
  with ACPICA's `acpiexec` on the tested methods
  (`tests/PlatformDevicesTests/FirmwareTableTests.swift`). Gap: nothing
  delivers general-purpose events or applies the reported changes to the
  kernel registry, because the registry's ACPI event path is
  `tarwin-device`'s and no manager exists. DeviceKit's match forms
  compare a whole property, so a manifest entry cannot match one string of
  a multi-string `dt.compatible`; the drivers' `probe` accepts such nodes
  but the manager would never offer them (`tarwin-device`'s
  `MatchForm.matches`, not this area's).
- At 2594, §19.4 rules 1 to 3 on a target. The statement above, read at
  2449, that §19.4 has run against no IOMMU outside the boot fence is out
  of date for SMMUv3. The conformance guest's `device.dma-isolation`
  (`conformance/guest/Sources/GuestCases/Devices.swift:891`, aarch64 only,
  run by `conformance/check-devices-guest.sh` on QEMU `virt` with
  `iommu=smmuv3` and two `edu` devices) has `tarwin-device`'s SMMUv3
  backend program the emulated unit and creates each mapping by
  `dma_buffer_create` through the system-call dispatcher. It checks that a
  requester with no domain is aborted and reported, that a mapping is
  reached byte for byte at an address the kernel chose, that nothing
  outside it is read or written, that direction is enforced, that the
  second slot's device cannot reach the first's mapping, that once the
  `DmaBuffer` is closed the address faults and the pages are unpinned
  (rule 3), and that a retired stream is aborted again. Not run here: the
  script needs QEMU 8.0 for the unit's global bypass register and this
  machine has 6.2. What it does not show: the `DmaCallPlatform` is the
  case's own (`Devices.swift:269`: its memory objects, pins and a
  xorshift word for the kernel's random source, so rule 2's "at random"
  is not exercised with the kernel's generator), not `tarwin-mm` in a
  kernel; rules 4 and 5 (peer-to-peer, PASIDs) have no on-target case;
  Intel VT-d has run only against QEMU's model under qtest
  (`drivers/virtio/Tools/BlockQTest/Sources/BlockQTest/TranslatedDisk.swift`),
  and `AmdViRegisters` and `RiscvIommuRegisters` have no conformer outside
  tests, so AMD-Vi and the RISC-V IOMMU have run against nothing.
  `DevicePowerHardware`, `DeviceResetHardware`, `MsiConfigPlatform` and
  `MsiXTablePlatform` still have no conformer outside tests (rechecked by
  search at 2594).
- At 2594 (AH-029, landed at 2580), §5.2 and §19.4 on the hosted machine:
  `HostedIOMMU`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/IOMMU.swift:159`)
  holds domains and attached devices; a device model's `deviceRead` and
  `deviceWrite` (`:517`, `:529`) reach only what its own domain maps, in
  the mapped direction, and anything else is blocked and recorded
  (`takeFault`, `:542`). The unit and a device attached with a
  translation cache keep an unmapped page reachable until `invalidate`
  and `invalidateDevice` (`:388`, `:412`), and `staleTranslationCount`
  (`:430`) is the number rule 3 requires to be zero before a page is
  reused; tests `Tests/TarwinArchHostedMachineTests/IOMMUTests.swift`.
  It has no PASIDs and no interrupt remapping (the latter is
  `MessageVectors.swift`, §18.2). **Gap:** no source outside
  `tarwin-arch-hosted` uses it (searched for `HostedIOMMU`), so it is not
  yet a backend of `tarwin-device`'s `Dma.swift`, and the hosted kernel
  has no device that does DMA through it.
- At 2645, the hosted machine's hardware models landed since 2594, read
  together because the finding is the same for each. All are in
  `tarwin-arch-hosted/Sources/TarwinArchHostedMachine`:
  - §19.4 rule 5 with §13.12: PASIDs and page requests on the hosted
    IOMMU, `SharedAddressing.swift` (`enableSharedAddressing`, `bind`;
    AH-034, landed at 2620). This replaces "It has no PASIDs" above.
  - §19.4 rule 4 ("only when both slots' drivers agree through DeviceKit and
    the platform's ACS and IOMMU configuration keep the transfer
    isolated"): device
    apertures and switches that either redirect requests to the unit or
    route them to a peer themselves, `PeerApertures.swift`
    (`connect(devices:redirects:)` `:170`, `reachesDirectly` `:203`, the
    platform fact a kernel reads, `mapAperture` `:283`; AH-035, landed at
    2628).
  - §13.2: large pages in the kernel-maintained translation unit,
    `KernelTranslation.swift` (`mapLarge` `:170`, `split` `:218`, `merge`
    `:249`, `largePageOrders(forPageBytes:)` `:349`, and a CPU that holds
    two sizes for one address refuses the access,
    `translationConflictCount` `:659`; AH-036, landed at 2634).
  - §23: stage two, guest entry and exits and list registers,
    `Virtualization.swift` (`HostedGuestSpace` `:31`, `HostedGuestCPU`
    `:353`, `HostedVirtualizationUnit` `:485`; AH-033, landed at 2613).
  - §25.8 (the guest and same-core rows): buffer clearing at the guest
    boundary and a core topology that detects two jobs sharing a core,
    `SpeculationBoundaries.swift` (`hostedGuestSpeculationControl` `:28`,
    `hostedCoreSharingAllowed` `:37`, `installCores` `:173`,
    `setCoreOccupant` `:252`; AH-037, landed at 2642).
  Each has host tests in `Tests/TarwinArchHostedMachineTests`. **Gap,
  the same for all five and for `HostedIOMMU` and `HostedTranslationUnit`
  above:** no source outside `tarwin-arch-hosted` names any of them
  (searched under `tarwin/` and `tessera/build/` for
  `HostedVirtualizationUnit`, `HostedGuestSpace`, `enableSharedAddressing`,
  `HostedAperture`, `.mapLarge`, `HostedProcessorModel`, `installCores`,
  `HostedTranslationUnit`, `HostedIOMMU`). They are hardware a kernel
  package could be tested against and none is: `tarwin-device`'s DMA,
  `tarwin-mm`'s large pages and revocation, `tarwin-hv` and the core
  scheduler of `tarwin-sched` have not run over them. What of the hosted
  machine other packages do use: its memory, traps and timers
  (`tarwin-mm/hosted`, `tarwin-loader/hosted`, `tarwin-security/hosted`,
  `tarwin-syscall/hosted/kernel-gate`), its idle and suspend states
  (`tarwin-power/Sources/TarwinPowerHosted`, 2627), its operating points
  and CPUs (`tarwin-sched/hosted`, 2639) and its panic paths
  (`tarwin-panic/tests/HostedPanic`).

- At 2679, the hosted machine models added since 2645: execution
  protection (AH-038,
  `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ExecutionProtection.swift`:
  executable pages, per-CPU execution controls, landing pads, pointer
  signing, for §6.7, §7.4, §10.3 and §25.2) and debug registers (AH-039,
  `DebugHardware.swift`: six breakpoints, four watchpoints and single-step
  a CPU, for §18.4 and §28.3). Both are models a host test runs a kernel
  path against; neither closes a gap of sections 6.7, 25.2 or 28.3, which
  are about the three instruction sets.

- At 2839, the change of 2806 (decisions PD-045 to PD-047), §19 with
  DeviceKit.md 10.4 and 14.1: `drivers/acpi-ec` is the driver of the ACPI
  embedded controller (`PNP0C09`,
  `drivers/acpi-ec/Sources/EmbeddedController/Driver.swift:246`). It
  offers a family of its own, `EmbeddedController` (`Family.swift`:
  read and write of the controller's address space, and the events
  raised since the last take), and `EmbeddedControllerFirmware` joins it
  to the AML interpreter of `drivers/platform` (`EmbeddedControl`
  regions, `_REG`, `_Qxx`). Evidence is the register model
  `EmbeddedControllerSimulation` with firmware compiled by `iasl`, a
  device-response campaign (DeviceKit.md 20.4) and four cost tests
  (`tests/EmbeddedControllerTests`); not run for this audit. **Gaps:**
  nothing has run against a controller or an emulator's model of one
  (QEMU has none, PD-047); `ECDriverEnvironment` has no conformer
  outside the tests, for the reason of the other drivers (no driver
  runtime); no `Battery`, `Thermal` or lid driver (DeviceKit.md 14.1,
  14.2, 13.3) consumes what `serveEmbeddedController` returns; the SMBus
  host behind a controller and a controller without an interrupt are not
  served (its README). The family is not one DeviceKit.md names: open
  question 21.
- Folded at 3028 (PD-049, PD-050 and PD-051, the changes of 3009 and
  3008; read, not run). `drivers/acpi-power` holds the ACPI power
  devices: the battery as DeviceKit.md 14.1's `Battery` family over
  `_BIX`, `_BIF`, `_BST` and `_BTP`, the adapter as its `Charger` over
  `_PSR`, the lid under `Sensors` (13.3) and the power and sleep
  buttons under `Input` (`Sources/ACPIPowerDevices/Battery.swift`,
  `Supply.swift`, `Button.swift`), with the methods evaluated through
  the ACPI namespace (`Sources/ACPIPowerFirmware/Platform.swift:28`).
  This narrows the gap of the entry above: a `Battery` and a lid driver
  now exist. **Gaps that stand:** `ACPIPowerEnvironment`
  (`Sources/ACPIPowerDevices/Firmware.swift:67`) has no conformer
  outside the tests (`tests/ACPIPowerDevicesTests/Machine.swift:88`);
  no source of the package names `EmbeddedController` or `acpi-ec`, so
  on a machine whose battery methods read controller fields nothing
  yet joins the two; its README has "Nothing here has run against
  hardware."; there is still no `Thermal` driver (14.2) over ACPI
  thermal zones. PD-051: a bus or device check (`Notify` 0, 1, 4) on a
  device that stays present is now also reported as
  `PlatformChange.notified`
  (`drivers/platform/Sources/PlatformDevices/ACPIChanges.swift:155`,
  `:161`), so a driver sees the notification its device was sent.
- Folded at 3525 (PD-052 to PD-054, the change of 3106; read, not
  run). This closes "there is still no `Thermal` driver (14.2) over
  ACPI thermal zones" of the entry above. `drivers/acpi-thermal` holds
  DeviceKit.md 14.2's `Thermal` family
  (`Sources/ACPIThermalDevices/Family.swift:96`) with two
  implementations: a zone (`Zone.swift`: `_TMP`, `_CRT`, `_HOT`, `_PSV`,
  `_AC0` to `_AC9`, `_ALx`, `_TZP`, in millidegrees) and a cooling
  device (`Fan.swift`: `_FIF`, `_FPS`, `_FSL`, `_FST`, or the node's
  power state for a fan without `_FSL`), and the active-cooling policy
  that joins them in the platform process
  (`Sources/ACPIThermalFirmware/Cooling.swift:14`,
  `ACPIThermalCooling`: a fan does the most any zone naming it asks,
  and everything when a zone's temperature is unknown). A thermal zone
  is published as a node with `acpi.object = "ThermalZone"`
  (`Sources/ACPIThermalFirmware/Platform.swift:14`). **Gaps that
  stand:**
  - `ACPIThermalEnvironment` (`Sources/ACPIThermalDevices/Environment.swift:10`)
    has no conformer and `ACPIThermalCooling` no caller outside the
    tests (`tests/ACPIThermalDevicesTests/Machine.swift:40`, `:144`); no
    platform process is built that publishes the zone nodes. Its README
    has "Nothing here has run against hardware."
  - 14.2 has the family carry "zone temperatures, trip points from
    firmware, fans and their curves, skin temperature estimates" and
    "Tarwin's thermal policy (Tarwin.md section 26.4) consumes them
    through the power service". The family has no skin temperature
    estimate, and nothing carries a zone's reading from it to the
    kernel's registry: by PD-052 the kernel reads the same ACPI zones
    itself (`tarwin-power/Sources/TarwinPowerACPI/AcpiThermalZones.swift`)
    and the driver's readings are "for the system". So §26.4 rule 1's
    "and from sensor drivers" still has no driver behind it (section 26,
    the entry on that rule; open question 9), and on an ACPI machine a
    zone would be evaluated by two readers, the kernel's and the
    driver's, each through its own path to the interpreter.
  - Not implemented, as its README states: passive cooling (`_PSL`,
    `_TC1`, `_TC2`, `_TSP`), `_SCP`, `_ART` and `_TRT`; the driver does
    not act on `_HOT` or `_CRT` (left to the kernel's forced shutdown,
    §26.4).

- Folded at 3633 (PD-055 and PD-056, the change of 3621; tests
  run here, `SCMITests`, 31 passed). `drivers/scmi` holds four of the eight families of
  DeviceKit.md 14.3, `Clock`, `Regulator`, `Reset` and `PowerDomain`
  (`drivers/scmi/Sources/PlatformServices/Families.swift:48`, `:82`,
  `:109`, `:141`: a controller's resources numbered from zero, every
  operation synchronous), and one driver that provides them, Arm's SCMI
  over the shared-memory transport (`Sources/SCMI/Channel.swift`,
  `Platform.swift`, `Driver.swift:205`: it matches `arm,scmi` and
  `arm,scmi-smc`, and registers a family for each of the clock, voltage,
  reset and power-domain protocols the platform has). The doorbell of
  the second compatible is a call into firmware, which PD-056 puts on
  §19.2's "Firmware services for the device (ACPI methods, SCMI
  messages)" through
  `DeviceSlot.firmwareCall` (DV-016). **Gaps that stand,** as its README
  states under "Not here":
  - `SCMIEnvironment` has no conformer and no source outside
    `drivers/scmi` names it, `SCMIDoorbell` or any of the four controller
    protocols (searched in every package and in `tessera/build`): the
    driver runs against `SCMISimulation`, a model written from Arm DEN
    0056, and against no emulator or hardware.
  - 14.3 has "Consumers reach them through `PowerControl` (section 9.2),
    never directly by register access": no manager code maps a device's
    `clocks`, `resets`, `power-domains` or supplies onto the families,
    so no `PowerControl` reaches them.
  - Of 14.3's families, `PinControl` and `Interconnect` still have no
    declaration under `drivers/`, and `Mailbox`, which 14.3 gives
    "Messages to co-processors and firmware (SCMI and vendor
    protocols)", is not what the SCMI driver sends through: it rings its
    own doorbell. Delayed responses, notifications, the other SCMI
    protocols and transports are not implemented.
- §19.1 at 3633, found by the fuzzer (FZ-019, the change of 3610).
  **Defect:** `probePciFunction`
  (`tarwin-device/Sources/TarwinFirmware/PciEvidence.swift:126`), the
  kernel's read of a PCIe function during enumeration, walks the
  extended capability list at offsets up to `0xffc` (`:243`) and, at an
  access-control capability, reads and writes `offset + 4` (`:237`,
  `:239`, `:241`) without checking that the capability lies below
  `0x1000`. A function whose list ends in an ACS header in the last
  word of its space makes enumeration read and write offset `0x1000`,
  which under §19.1's "ECAM configuration space" is the first register
  of the next function, so a device that hot-plug brings from outside
  directs a kernel access at another function. Read
  here in the source at 3633 and still present; recorded by
  `conformance/fuzz/README.md` ("Open findings",
  `access-outside-configuration-space`) with a replayable seed, and
  held as a known issue by
  `conformance/fuzz/tests/FirmwareFuzzTests/FirmwareFuzzTests.swift:8`.
- Folded at 4111 (PD-057 to PD-061, the changes of 4021 and 4087; read,
  tests not run), DeviceKit.md 6.4 with §21.4: `drivers/usb-net`
  (`Sources/UsbNetwork`: `Function.swift`, `Blocks.swift`,
  `Driver.swift`) is a generic class driver for CDC ECM and NCM
  functions over a `UsbDevice` ring session, serving one network ring
  pair of `TarwinNetWire` records; `Sources/UsbNetworkSimulation` is the
  device its tests run it against. By PD-061 an interface node's
  `UsbDevice` endpoint reaches the whole function the interface leads
  (`usbFunctionInterfaces`, `drivers/usb/Sources/UsbHost/Functions.swift`),
  which DeviceKit.md 10.2 does not state. **Gaps:** the package has no
  executable and nothing outside it and its tests names its driver, so
  it runs against the simulation only, on no controller and under no
  DeviceKit launch; the scope of PD-061 is a choice where DeviceKit.md
  is silent, recorded as a decision and not in the specification.

- Folded at 4400 (PD-062, PD-063, the change of 4286; read, tests not
  run), DeviceKit.md 6.4 and 11.2 with §21.4: `drivers/usb-net` now has
  the node driver the 4111 entry found missing
  (`Sources/UsbNetwork/NodeDriver.swift`: `UsbNetworkNodeDriver` binds
  the communication interface's node, takes its ring pair, frame memory
  and epoch from a `UsbNetworkEnvironment`, `:45`, and refuses to start
  when the node's `UsbDevice` scope does not cover the function) and a
  `NetworkInterface` family
  (`Sources/NetworkInterface/Family.swift:80`, `NetworkInterfaceEndpoint`:
  description, link, counters, receive filter and `framesWaiting`;
  frames travel the ring pair, never the endpoint). **Gaps that
  remain:** no source outside the package's tests conforms to
  `UsbNetworkEnvironment`, names `UsbNetworkNodeDriver` or imports
  `NetworkInterface` (searched in every package and `tessera/build`),
  and the package still has no executable, so the driver runs under no
  DeviceKit launch and `tarwin-net` reads no interface through the
  family. DeviceKit.md 11.2 lists what the family carries without a
  method surface; the surface is PD-062's choice, held "until a shared
  package holds it".
- Folded at 4484 (PD-064 and PD-065, the change of 4477; read, tests
  not run), §19.2 ("Clocks, resets, regulators and pin control that are
  not firmware-managed are provided by platform drivers in user space,
  themselves DeviceKit drivers, through DeviceKit's platform
  services"): the `PinControl` family now has a declaration
  (`drivers/scmi/Sources/PlatformServices/PinControl.swift`) and a
  driver, `PinctrlSingleDriver`
  (`drivers/pinctrl/Sources/PinctrlSingle/Driver.swift`), for the
  device-tree `pinctrl-single` and `pinconf-single` controller, with the
  binding read from a flattened device tree (`Description.swift`). The
  statement above that `PinControl` has no declaration under `drivers/`
  is closed by it; `Interconnect` still has none. **Gaps that stand:**
  the driver runs against `PinctrlSingleSimulation`, a model written
  from the binding ("nothing holds it to real hardware",
  `drivers/pinctrl/README.md`); no manager code selects a device's
  `pinctrl-0` state through the family, so it has no consumer; the
  binding's GPIO ranges and interrupt-controller part are not
  implemented.

- Re-read at 4705, clause by clause, caller by caller. What the entries
  above record still holds where this entry does not say otherwise:
  `enumerateMachine`, `KernelDeviceSpace`, every `DeviceCallMachine`,
  `DevicePowerHardware`, `DeviceResetHardware`, `MsiConfigPlatform`,
  `MsiXTablePlatform`, `AmdViRegisters`, `RiscvIommuRegisters` and
  `DriverRestartPlatform` have no constructor, caller or conformer
  outside tests (searched in every package and `tessera/build`); a
  `HardwareRegistry` is made outside tests only by the conformance
  guest's device cases and the `BlockQTest` harness; the only reader of
  the registry outside `tarwin-device` is the device power plane of
  `tarwin-power` (`Sources/TarwinPowerDevices/DevicePowerPlane.swift:72`,
  section 26). `kernel/Tests/TarwinDeviceKernelTests` (`DeviceSpaceTests`,
  `MmioRangeTests`, `DmaTests`, `InterruptTests`) run here, 37 passed.
  What is new in this reading:
  - **Gap, §19.2 ("PCIe configuration access, filtered: writes that move
    BARs, change bus numbers, alter ACS or disable the IOMMU's control
    are refused"):** the filter is `PciConfigWriteFilter`
    (`tarwin-device/Sources/TarwinDevice/PciConfigWriteFilter.swift:276`).
    It refuses every write that is not to a register of a table of
    writable registers given at construction (`policy`, `:316`), and
    marks the BAR and bus-number bytes and the first eight bytes of each
    ACS, ATS, PRI and PASID capability as never writable. No source
    outside the tests constructs one (the only construction is the test
    extension `tests/TarwinDeviceTests/HostStorage.swift:63`), none
    makes a `PciWritableConfigRegister`, so no source classifies a
    register as writable, and `scanSecurityCapabilities` (`:233`) has no
    caller. Enumeration itself (`probePciFunction`,
    `Sources/TarwinFirmware/PciEvidence.swift:126`) finds the ACS
    capability only: `PciFunctionEvidence` (`:63`) carries the place of
    no ATS, PRI or PASID capability, which the filter needs for "disable
    the IOMMU's control". As built, a composition that wrapped a
    function's configuration space in the filter with an empty table
    would refuse a driver every configuration write, the command
    register's among them; DV-037 calls it the "trusted-enumeration
    write filter" and no decision records who classifies registers.
  - **Gap, §19.3 ("Device-nGnRE on aarch64"):** the aarch64 encoding of
    the `device` cache policy is MAIR index 1, attribute byte `0x00`,
    Device-nGnRnE, and index 3, byte `0x04`, Device-nGnRE, is what the
    `uncached` policy selects
    (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/StageOne.swift:3` to
    `:8`, `armCacheAttrIndex` `:20`, `:23`, `:25`; decision MM-050). No
    source outside the tests implements `DeviceCallMachine.mapRegisters`,
    so nothing yet turns `DeviceCache.register` into a policy; the one
    device page mapped into a user table on a target, the conformance
    guest's doorbell, is mapped with `.device`
    (`conformance/guest/Sources/GuestCases/GpuDoorbell.swift:296`), that
    is as Device-nGnRnE. A register mapping made with the policy named
    for devices therefore has an attribute other than the one the clause
    names, and an `uncached` Memory object of ordinary RAM (§13.3) is
    mapped as device memory on aarch64, where x64 and rv64 map it as
    uncached RAM (`tarwin-arch-x64/.../StageOne.swift:15`,
    `tarwin-arch-rv64/.../StageOne.swift:9`). The x64 (UC) and rv64
    (PBMT IO) encodings agree with the clause.
  - §19.3 ("never executable and never shared with another process"):
    `SlotMmioMapQuery.map` answers only the process of the slot's lease
    (`Sources/TarwinDevice/MmioCalls.swift:259`) and refuses
    write-combining for an aperture not marked as a frame buffer
    (`:270`); enumeration marks a prefetchable BAR of a display-class
    function so (`Sources/TarwinFirmware/MachineInventory.swift:603`)
    and no firmware device. That the mapping is not executable is left
    to the `mapRegisters` of a composition (first sub-item above).
  - **Gap, §19.4 rule 4 ("only when both slots' drivers agree through
    DeviceKit") and rule 5 ("PASIDs bound to process page tables"):**
    the mechanisms are `IoDomain.createPeer`
    (`Sources/TarwinDevice/Domain.swift:144`, over a `PeerDmaConsent`),
    `SvaDomain` (`Sva.swift:78`) and `tarwin-mm`'s
    `SharedVirtualAddressingTable`
    (`tarwin-mm/Sources/TarwinMM/SharedVirtualMemory.swift:72`). Outside
    tests `createPeer` and `SvaDomain` have no caller, and the table is
    made only by the conformance guest's memory cases
    (`conformance/guest/Sources/GuestCases/Memory.swift:1013`).
    `DmaCreateCall` is the only DMA provider, `KernelDeviceContext` has
    no context for either rule, and the ABI of `tarwin-syscall` names no
    call for a peer mapping or a PASID. The specification names none
    either: open question 29.
  - **Gap, §19.5 ("fixed-size descriptor rings in shared Memory")**: the
    kernel's initialization of a device ring is `IoRingMapping`
    (`Sources/TarwinDevice/IoRing.swift:7`), constructed only by the
    `BlockQTest` harness
    (`drivers/virtio/Tools/BlockQTest/Sources/BlockQTest/BlockChannel.swift:18`,
    `Network.swift:209`). No kernel source makes the Memory object of a
    ring, its `Event`s, or gives either to a driver; the consumers
    (`tarwin-block/Sources/TarwinBlock/Queue.swift:359`,
    `tarwin-net/Sources/TarwinNet/InterfaceTx.swift:420`,
    `NetRxDriver.swift:60`) take a `RingEndpoint` their caller made.
    How a driver registers a queue is the gap of section 20.1.
  - **Gap, §19.1 ("its changes (hot-plug, removal, surprise
    removal)")**: the registry records a change when its owner stages a
    new inventory (`HardwareRegistry.stage`, `commit`,
    `KernelDeviceSpace.reconcile`,
    `kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:436`),
    and `reconcile` has no caller outside tests. No source of
    `tarwin-device` reads a PCIe slot's presence or link state, takes a
    hot-plug interrupt or receives an ACPI notification (searched for
    "hotplug", "presence" and "surprise" in its sources: comments and
    the `Unplug` reason only); the ACPI notifications are followed in
    user space by `drivers/platform` and applied to no registry (the
    entry above). So nothing decides that a removal was a surprise.
  - §19.1, the defect of FZ-019: read again, still present
    (`Sources/TarwinFirmware/PciEvidence.swift:236` to `:243`: the walk
    admits an offset of `0xffc` and reads and writes `offset + 4`).
  - **Gap, §19.6 rules 2 to 4:** two mechanisms exist and are not
    joined. What runs when a driver dies or its slot is closed is the
    device space's revocation (`lastHandleClosed`,
    `KernelDeviceSpace.swift:1306`, then `settle`): rule 1's order
    through `GroupTeardown`. `DeviceRestartCoordinator`
    (`Sources/TarwinDevice/DriverRestart.swift:134`), which holds the
    kept requests, the replacement's epoch, the resume steps and the
    budgets of rule 6, is used by no source outside its tests, and the
    device space does not name it. So no source keeps a block or
    network queue across a driver's death, resubmits on the
    replacement, or reports the gap to a stream with `OVERRUN`; the
    per-driver replay (`drivers/virtio/Sources/VirtioBlockService/Restart.swift:11`,
    `tarwin-block/Sources/TarwinBlock/PortBlockQueue.swift:131`) is
    called by the `BlockQTest` harness only. "DeviceKit's watchdog
    declares it hung" has no source: no DeviceKit manager exists.

- Folded at 5156 (PD-066 to PD-070, the change of 5115; read, tests not
  run). `drivers/hid-sensors` is the first driver of DeviceKit.md 13.3's
  `Sensors` family other than the ACPI lid: `HIDSensorLayout`
  (`drivers/hid-sensors/Sources/HIDSensors/Layout.swift:113`) finds the
  sensors of a HID report descriptor of the Sensors usage page,
  `HIDSensorHub` (`Hub.swift:34`) reads what each declares and
  configures rate, batching and wake (13.3 items 2 and 3), and samples
  go to the service as ring records (`SampleRing.swift:42`, `:85`),
  with `SensorsFamily` and `SensorHubEndpoint` (`Family.swift:73`,
  `:66`) as the control side. Kinds served: accelerometer, gyroscope,
  magnetometer, barometer, illuminance, proximity, gravity, rotation
  vector, temperature and humidity. **Gaps, as its README states:** no
  bus binding hands a hub to it (`drivers/i2c-hid` and the USB HID class
  driver bring every HID device up as an input device; no source
  outside the package names `HIDSensors`) and no `Driver` registers
  `SensorsFamily`, so the family has no instance; of 13.3 item 1's
  list, hinge angle, the tablet-mode switch and the colour of ambient
  light have no driver; the usage and unit numbers are "from the HID
  Sensor Usages tables as the author knows them", checked against no
  captured descriptor (PD-067); the sensor service of items 2 and 4
  does not exist. DeviceKit.md fixes neither the units of a sample nor
  the record of the ring; PD-066 and PD-068 choose them, with the kinds
  numbered as LibTessera 16.2 numbers them. Its temperature sensor is
  not a thermal zone: nothing carries a reading to the kernel's
  registry, so §26.4 rule 1's "and from sensor drivers" is where the
  acpi-thermal entry above left it.

- Folded at 5363 (DV-102 and DV-103, the change of 5294;
  `RestartTests` run here, 14 tests passed). §19.6: the gap of rules 2
  to 4 above ("two mechanisms exist and are not joined") is closed
  inside `tarwin-device`. `KernelDeviceRestarts`
  (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceRestarts.swift:95`)
  keeps one `DeviceRestartCoordinator` per leased group, found by
  group or by node, and joins it to the device space's revocation:
  - Rule 1 and rule 2: the composition's group teardown is wrapped in
    `RestartTeardown` (`:539`), so the registry still orders the
    revocation and the coordinator follows it step by step; the data
    paths keep their requests (`DeviceRestartHardware.preserve`,
    `:21`) inside the first step, before interrupts are masked.
  - Rule 3: a lease is admitted from the new
    `DeviceCallMachine.slotCreated(lease:koid:)`
    (`KernelDeviceContext.swift:81`, called at `:244`); the next lease
    of the group with a newer epoch is the replacement, and `admit`
    (`:255`) replays block requests, resumes network queues and
    signals the stream gap; a step that cannot finish is retried by
    `poll` (`:477`).
  - Rule 4: `signalStreamGap` (`:28`) is the hook for `OVERRUN`.
  - Rule 5: `KernelDeviceSpace.commit(restarts:teardown:hardware:)`
    (`:600`) completes the pending operations of a lease whose node
    the registry reports removed with `DeviceRemoved`
    (`completeRemoved`, `:31`).
  - Rule 6: the downtime is measured from the first failure and
    reported with `missedBudget`
    (`testARestartLongerThanItsBudgetIsReportedAsMissed`); a late
    restart still resumes (DV-103, point 5).
  - "DeviceKit's watchdog declares it hung": `fail(group:failure:)`
    (`:349`) takes the declaration; a DMA fault withdraws the live
    lease through `KernelDeviceSpace.withdraw(koid:)`
    (`KernelDeviceSpace.swift:1457`).
  - A benchmark holds one whole restart and one declaration flat
    beside 4,000 tracked groups
    (`kernel/Tests/TarwinDeviceKernelTests/DeviceSpaceBenchmarkTests.swift:83`).
  - **Gaps that stand:** `DeviceRestartHardware` has no conformer
    outside the tests' board, so no block queue is kept or replayed,
    no network queue resumed and no stream told `OVERRUN` by it
    (the package's README: "nothing composes it with `tarwin-block` or
    `tarwin-net` yet, and no restart time has been measured on
    hardware"); `slotCreated` has a default that does nothing and no
    machine outside tests overrides it; nothing calls `fail` with
    `.hung`, there being no DeviceKit manager; `TarwinDeviceKernel` is
    not in the linked kernel's module list. Rule 6's budgets are
    therefore measured against a test clock only.
  - **The decisions are not on main.** The rows DV-102 and DV-103 were
    added to `docs/decisions.md` by the change of 5294 and removed by
    the push that landed as 5338 (see "Editing this file"); the
    sources, `TARWIN-CHANGES.md:296` and
    `tarwin-device/README.md:306` cite them. What they decide, read
    from the file at 5319: the registry drives and the coordinator
    follows; the cause is `.terminated` unless declared; a full table
    leaves a lease untracked; removal is decided by the registry's
    events, and a device whose group changed is a removed node and a
    new one; `abandon` completes kept requests when DeviceKit starts
    no replacement; `release` makes a deliberate stop ordinary;
    budgets are measured, not enforced. Their owner has to put the
    rows back.
  - A question §19.6 leaves open, answered by DV-103 and recorded
    here until the rows return: rule 2 says "nothing returns an error
    to applications yet" and no rule says what happens to the kept
    requests when DeviceKit gives the node up (DeviceKit.md 8.5
    rule 4, the node `Failed`). See open question 32.

- At 6174, the change of 6075 (AH-054) was folded in: the hosted
  machine models a PCI Express hierarchy. Read; `PCIExpressTests` run,
  13 passed.
  - What it is:
    `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PCIExpress.swift`
    (`HostedPCIFunction` `:208`, `HostedPCIHostBridge` `:510` with
    `addRootPort` `:675`, `addIntegratedEndpoint` `:695`, `insert`
    `:716`, `insertSwitch` `:738`, `remove(below:)` `:767`, and
    `HostedPCIConfigurationAccess` `:1050`) and `PCIExpressMemory.swift`:
    configuration space by segment and requester, base address
    registers that decode where they are programmed, MSI and MSI-X
    delivered to the interrupt controller model, the interrupt pin,
    hot-plug reported by a root port, resets (function, secondary bus,
    slot power) and the D0 and D3hot power states with their recovery
    times.
  - What the decision bounds (AH-054, `docs/decisions.md`): only the
    first 256 bytes of configuration space and no extended capability;
    one device or switch per slot; no power state other than D0 and
    D3hot. A driver or enumeration path that needs an extended
    capability (AER, SR-IOV, ACS, the extended part of §19's PCI
    evidence) finds none on this machine.
  - What has not happened: no source outside `tarwin-arch-hosted`
    names `HostedPCIHostBridge`, `HostedPCIFunction` or
    `HostedPCIConfigurationAccess`. The tests drive the model with a
    kernel written in the test file (`PCIKernel`,
    `Tests/TarwinArchHostedMachineTests/PCIExpressTests.swift`), and
    the package does not depend on `tarwin-device`. So §19.1 "buses
    ... enumerate their children", §19.2's matching on PCI evidence
    and §19.6's removal rules, as `tarwin-device` implements them
    (`PciEnumerationAccess`,
    `tarwin-device/Sources/TarwinFirmware/PciEvidence.swift:11`), have
    not run over this hierarchy: no conformer of `PciEnumerationAccess`
    reads the model, and the hosted kernel
    (`tessera/build/tarwin-hosted`) does not construct a bridge. The
    model is the hardware half; the status of §19 does not change.
- Folded at 6370 (DV-106 and the closing of FZ-019, the change of 6268;
  read, `PciConfigClassification` tests run: 10 passed), §19.2 ("the
  kernel exposes it **filtered**") and §19.1.
  - **The defect of FZ-019 is closed.** The entries above ("§19.1 at
    3633, found by the fuzzer" and "the defect of FZ-019: read again,
    still present") are superseded. `probePciFunction`
    (`tarwin-device/Sources/TarwinFirmware/PciEvidence.swift:133`) no
    longer walks the extended capability list itself: it calls
    `PciConfigWriteFilter.scanSecurityCapabilities`
    (`tarwin-device/Sources/TarwinDevice/PciConfigWriteFilter.swift:233`)
    at `PciEvidence.swift:244`. The scan visits at most 64 capabilities,
    keeps a bitmap of visited dwords, refuses a next pointer outside
    `0x100...0xffc` or unaligned, and admits a security capability only
    through `PciConfigSecurityCapability.init?(kind:offset:)` (`:38`),
    which refuses an offset above `0xff8`; the `offset + 4` the probe
    then reads and writes for ACS (`PciEvidence.swift:251`–`:255`) is
    therefore inside the 4 KiB space. A chain the scan refuses gives
    `security = nil`, no ACS evidence, and so no filter for the
    function.
  - The function's ACS, ATS, PRI and PASID capabilities are now in its
    evidence (`PciFunctionEvidence.securityCapabilities`,
    `PciEvidence.swift:89`), which supersedes the sentence of the §19.2
    entry above that the evidence "carries the place of no ATS, PRI or
    PASID capability", and `scanSecurityCapabilities` has this caller.
  - `PciConfigClassifier`
    (`tarwin-device/Sources/TarwinDevice/PciConfigClassification.swift:33`,
    `classify` at `:74`) derives a function's writable registers from
    its configuration space (the command register's bits `0x0557`, the
    Device Control bits `0x791f`, Device Control 2 `0x041f`, MSI, MSI-X
    and power management), and
    `FilteredSlotConfigSpace.init?(classifying:extendedSpace:storage:)`
    (`:236`) builds the filtered view from it.
  - **Gap that stands, §19.2.** The only callers of the `classifying:`
    initializer are tests
    (`tarwin-device/kernel/Tests/TarwinDeviceKernelTests/Board.swift:242`,
    `tarwin-device/tests/TarwinDeviceTests/PciConfigClassification.swift:92`).
    No kernel composition classifies a function it enumerated, so no
    driver host of a kernel has a filtered configuration space; the
    part of the §19.2 entry above that says so ("No source outside the
    tests constructs one") stands with the constructor now present.
- **The rows DV-102 and DV-103 are back** (the change of 6268;
  `docs/decisions.md:1867`, `:1868` at 6370). The entry above headed
  "The decisions are not on main" is superseded, and what it copied
  from the file at 5319 is now what the rows say.
- Folded at 6511 (PD-073 to PD-077, the change of 6421; read, tests
  not run), §19 and DeviceKit.md 10.2, 11.2. DeviceKit.md's family
  table lists `Serial` ("USB CDC-ACM and other serial devices",
  `tessera/roadmap/DeviceKit.md:576`) and defines no interface for it;
  `drivers/usb-serial` now gives it one and its first driver.
  - The family is the target `SerialPort`
    (`drivers/usb-serial/Sources/SerialPort/Family.swift:57`
    `SerialPortEndpoint`, `:65` `SerialFamily`;
    `Wire.swift:131` `SerialRequest`, `:225` `SerialEvent`): a control
    interface and one ring pair of 64-byte records with bytes inline
    (PD-073), a non-data request as a barrier in the byte stream
    (PD-074).
  - The class driver is `UsbSerialDriver`
    (`Sources/UsbSerial/Driver.swift:68`) over a `UsbDevice` ring
    session scoped to the function's interfaces, with
    `UsbSerialFunction` (`Function.swift:10`) reading the CDC ACM
    descriptors and `UsbSerialNodeDriver` (`NodeDriver.swift:224`) as
    the DeviceKit driver of the node. Bytes are held back, never
    dropped (PD-075).
  - **Gaps.** `UsbSerialEnvironment` (`NodeDriver.swift:35`) has one
    conformer, in the tests (`tests/UsbSerialTests/NodeDriverTests.swift:113`);
    the device is `UsbSerialSimulation`'s model on the simulated xHCI
    controller, so nothing has run against a device or an emulator's.
    No `Package.swift` or script other than its own names
    `usb-serial` or `UsbSerial`: no driver host loads it and no client
    of the family exists. The package states what it does not do
    (`drivers/usb-serial/README.md`, "Not written"): a class control
    request the device never answers stays outstanding after bring-up
    (PD-077: a `UsbDevice` ring session has no time limit on control
    requests), no remote wake, no vendor bridges. The package's tests
    are not in the host-suite registry (section 34).
  - Not a gap of §19: the kernel side of DeviceKit names no family.
    The family's interface is fixed here by PD-073 and not by
    DeviceKit.md; DeviceKit.md 11.2 is unchanged.

- Folded at 7069 (PD-078, the change of 6809; read, tests not run),
  §19 with DeviceKit.md 10.2. The limitation the 6511 entry above
  quotes from PD-077 ("a `UsbDevice` ring session has no time limit on
  control requests") is closed: a control request queued on the
  default endpoint has the host's time limit, measured on the
  controller's microframe counter
  (`drivers/usb/Sources/UsbHost/Controller.swift:150`
  `controlDeadlines`, kept in queue order; `:551` and `:681` complete
  the expired request `timedOut` and those behind it `cancelled`;
  `:868` the sweep `service()` makes). Bulk, interrupt and isochronous
  transfers keep no limit of the host's. `UsbSerialDriver` now answers
  a line request the device never answers `failed`. The other gaps of
  the 6511 entry (one conformer of `UsbSerialEnvironment`, in the
  tests; no driver host loads the driver) stand.
- Folded at 7069 (PD-079 to PD-083, the change of 7059; read, tests
  not run), §19 and DeviceKit.md 6.4, 10.2, 13.1. DeviceKit.md 13.1
  names what the `Audio` family carries ("endpoints for playback and
  capture with supported formats, sample rates and channel layouts;
  jack and connection detection; volume and mute controls exposed by
  the hardware") and not its shape; `drivers/usb-audio` gives it one
  and its first driver, as `usb-serial` did for `Serial`.
  - The family is the target `AudioDevice`
    (`drivers/usb-audio/Sources/AudioDevice/Family.swift:190`
    `AudioEndpoint`, `:198` `AudioFamily`; `Wire.swift:36`
    `AudioRequest`, `:139` `AudioEvent`): one endpoint is one
    direction, its client holds an A.4 ring pair of 64-byte records
    and a sample buffer (PD-079). The buffer
    (`Buffer.swift:77` `AudioBufferDriver`, `:157`
    `AudioBufferClient`) carries the hardware position with its
    monotonic time in a header the driver writes under a sequence
    word (PD-080), which is 13.1 item 2 ("the driver reports the
    hardware position with timestamps on the monotonic clock at least
    once per period").
  - The class driver is `UsbAudioDriver`
    (`Sources/UsbAudio/Driver.swift:158`) over a `UsbDevice` ring
    session, with `UsbAudioFunction` (`Function.swift:110`) reading
    the AudioControl topology and the streaming settings of revisions
    1 and 2 (PD-083); positions are stamped from the controller's
    frame counter carried to the monotonic clock (PD-081), and
    playback packets follow the rate or the device's feedback
    endpoint (PD-082). `ScaleTests` is its benchmark.
  - **Gaps.** There is no DeviceKit node driver around
    `UsbAudioDriver` (`drivers/usb-audio/README.md`, "Not written":
    "probe, bring-up budget, endpoint registration, power
    transitions"), so unlike `usb-serial` nothing presents it as the
    driver of a node. The device is `UsbAudioSimulation`'s headset on
    the simulated xHCI controller: nothing has run against a device
    or an emulator's. No source outside `drivers/usb-audio` names
    `AudioDevice` or `UsbAudio` (searched in every package and in
    `tessera/build`; `drivers/mac-audio` has types of its own), so no
    driver host loads it and the family has no client: 13.1 item 4's
    audio service does not exist in the tree. Also not written:
    implicit feedback, revision 3, compressed and 8-bit formats,
    selector and mixer controls, DSP offload (13.1 item 3, which is
    optional). The package's tests are not in the host-suite registry
    (section 34).
  - Not a gap of §19: the kernel side of DeviceKit names no family.
    The family's interface is fixed by PD-079 and PD-080 and not by
    DeviceKit.md; 13.1 is unchanged.
- Folded at 7069 (AH-058, the change of 6879; read, tests not run),
  §19.1 ("The kernel enumerates the firmware-described devices (ACPI
  namespace or device tree)") with §5.2 and §6.6, on the hosted
  machine only. `HostedMachine.firmwareTree(_:)`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareTree.swift:285`)
  writes the machine a test built (CPUs, idle tables, clusters and
  operating points, thermal zones, the counter's frequency) and a
  `HostedFirmwareDescription` of its board (`:69`) as a flattened
  device tree, version 17, with the arm64 bindings, or nil for a board
  that cannot be stated exactly. **To verify:** the decision's purpose
  is "so a test reads the same machine from firmware that it then runs
  on", and no reader of the kernel is yet such a test. The ten tests
  of `FirmwareTreeTests.swift` read the bytes back with a reader of
  their own (`ReadTree`, `:9`), and no source outside
  `tarwin-arch-hosted` calls `firmwareTree`: `tarwin-device`'s
  device-tree enumeration, `tarwin-power`'s idle and operating-point
  readers and `tarboot`'s firmware tables have not been given a tree
  it wrote. It changes no status: the hosted machine is a model a host
  test runs, not a target of §5.
- At 7240 (DV-108, DV-109; tests run), §19.1 and DeviceKit.md 10.3 and
  A.2. Two statements above are out of date.
  - "`TarwinFirmware`'s device-tree inventory refuses the trees QEMU
    generates for the Arm and RISC-V `virt` boards": it now inventories
    them whole. A `reg` is a register range only below buses that
    carry `ranges` up to the root, whatever their `compatible`; a `reg`
    below any other bus (`/cpus`, I2C, a PCI host bridge's children)
    is an address local to that bus and the node has no register
    range; `device_type = "cpu"` nodes are kernel-owned
    (`tarwin-device/Sources/TarwinFirmware/FirmwareMmio.swift`
    `memoryMapped`, `physicalEntries`; `MachineInventory.swift`).
    `FirmwareBoardTreeTests` dumps the trees from QEMU for aarch64
    `virt` (GICv2 and GICv3) and riscv64 `virt` and checks processors,
    the interrupt controller, and each UART, RTC and virtio node's one
    register range and decoded interrupt. `drivers/platform`'s two
    parity tests that skipped on this (`RegistryTests.swift`,
    `testTheArmBoardsTreeBindsToTheKernelsInventory`,
    `testTheRiscVBoardsTreeBindsToTheKernelsInventory`) now run and
    pass.
  - "DeviceKit's match forms compare a whole property": a comparing
    form now matches when the whole value or any one element of a
    list property satisfies it
    (`tarwin-device/Sources/TarwinDeviceKit/Matching.swift`
    `MatchForm.matches`; `DeviceKitMatchingTests`
    `testAListPropertyIsMatchedByAnyOfItsElements`), so a manifest
    entry naming one `compatible` string or one `_CID` is offered a
    node that carries several. `drivers/platform`'s single-value
    match views (PD-012) are no longer needed for that and still
    work.
  - It changes no status. Still open in §19: no system call creates a
    slot, no firmware-call service table, `DmaMemoryPins` has no
    conformer outside tests, legacy VT-d has no `DmaTranslation`
    adapter, page requests are not serviced, AMD-Vi interrupt
    remapping, x64 I/O ports, peer DMA and PASID calls.
  - Read against its sources at 7358; it stands. `memoryMapped`
    (`FirmwareMmio.swift:362`) asks one or two address and size cells
    of the parent and `ranges` of every bus from there to the root, and
    `physicalEntries` (`:425`) returns no range for any other `reg`,
    rejecting only one that is not whole entries (`:434`);
    `MachineInventory.swift:187` marks `isProcessor` nodes
    kernel-owned. `MatchForm.matches` (`Matching.swift:22`) tries the
    whole value, then each element of an array, one level deep;
    `present` returns before either. Run here: `DeviceKitMatchingTests`
    (6 tests) and `FirmwareBoardTreeTests` (8 tests, the aarch64 `virt`
    trees with GICv2 and GICv3 and the riscv64 `virt` tree dumped from
    the installed QEMU), all passed. Not run: `drivers/platform`'s two
    parity tests. DeviceKit.md Appendix A.2 now states the list rule
    itself (DK-D14, see Corrections), so DV-109 records an
    implementation of the text, no longer a choice where it is silent.

- Folded at 7266 (PD-084, the change of 7118; read, tests not run),
  DeviceKit.md 14.3 (`RealTimeClock`: "Wall-clock persistence for the
  time service") with §17.1 (`UTC`, "set only by the time service")
  and §26.2 (wake sources). `drivers/rtc` gains a fourth clock,
  firmware's own: the ACPI Time and Alarm device (`ACPI000E`).
  - `ACPITimeAlarmClock`
    (`drivers/rtc/Sources/RealTimeClockDriver/ACPITimeAlarm.swift:30`)
    conforms to `RealTimeClock` and reaches the device only through
    `ClockFirmware` (`:20`), the evaluation of one control method. A
    device that reports no real time is not a clock; local time with
    a zone is read as UTC; the one wake alarm is programmed into both
    of firmware's timers (`setAlarm` `:191`, `cancelAlarm` `:218`).
    `RealTimeClockDeviceDriver` matches it by `acpi.hid` and
    `acpi.cid` (`Driver.swift:219`, `:221`), builds it at `:272`, and
    takes the wake notification through `firmwareNotified` (`:340`).
  - The control methods come from the platform's AML namespace:
    `ACPINamespaceClockFirmware`
    (`drivers/platform/Sources/PlatformClocks/ClockFirmware.swift:13`;
    `notification(in:)` `:55`, `clockFirmware(of:)` `:66`), a new
    target `PlatformClocks` of `drivers/platform`
    (`Package.swift:18`).
  - Tests: 17 in `drivers/rtc/tests/RealTimeClockDriverTests/TimeAlarmTests.swift`
    and 2 in `drivers/platform/tests/PlatformDevicesTests/ClockFirmwareTests.swift`,
    under the registry's `drivers.rtc` and `drivers.platform`.
  - **Gaps that stand.** No source outside the driver, `PlatformClocks`
    and their tests calls `firmwareNotified` or `clockFirmware(of:)`
    (searched in every package's sources): no driver host carries a
    `Notify` of the namespace to the driver, which is the gap
    recorded for every other driver of `drivers/` (no driver host
    loads one). The alarm is the hardware half of a wake source: §26.2
    names "timers flagged as wake sources", and nothing joins a wake
    timer of `tarwin-time` or `tarwin-power`'s wake alarms to a
    clock's `setAlarm` (section 26, §26.2 entries). The status of the
    section does not change.

- Folded at 7347 (the change of 7292; read, tests not run),
  DeviceKit.md 13.1 rule 1 ("Audio drivers (integrated codecs and
  DSPs, USB audio class, …) implement the `Audio` family") with 6.4.
  - `UsbAudioNodeDriver`
    (`drivers/usb-audio/Sources/UsbAudio/NodeDriver.swift:260`) is a
    `Driver`: `probe` `:292`, `start` `:297`, `stop` `:444`, `suspend`
    `:460`, `resume` `:476`, `prepareForRemoval` `:497`. It opens a
    `UsbDevice` session on the node of the function's AudioControl
    interface, publishes one child node for each stream and registers
    `Audio` on it (`:414`); the endpoint is `UsbAudioStreamEndpoint`
    (`:223`). `NodeDriverTests.swift` has 10 tests.
  - **Gaps that stand.** No source outside `drivers/usb-audio` names
    `UsbAudioNodeDriver`: no driver bundle or image carries it, and
    there is no audio service to open the `Audio` family (DeviceKit.md
    13.1 rule 2: "DMA ring buffers mapped into the audio service").

- Folded at 7724 (DV-110, DV-111, the change of 7672; read, tests
  not run), §19.4 rule 2 ("`DmaBuffer.create(domain, memory, range,
  direction)` pins a Memory object range and maps it at an I/O
  virtual address the kernel chooses at random within the domain"):
  - `DeviceDmaHardware` gains `prepare(_:span:)`
    (`tarwin-device/kernel/Sources/TarwinDeviceKernel/DeviceDma.swift:58`,
    default nil `:99`), called by `DmaBuffer.create` in the calling
    thread before the handle-table lock and the device lock, so a pin
    that must bring a page back from the compressed pool, swap or a
    file waits under no device lock (DV-110).
  - The new package `tarwin-device/device-memory` (`TarwinDeviceMemory`)
    has `DmaPagePins` and `MemoryDmaPins<Gate>`
    (`Sources/TarwinDeviceMemory/MemoryDmaPins.swift:43`), the first
    conformer of `DmaMemoryPins` outside tests: it pins through
    `MemoryComposition.pinObject` of `tarwin-mm`, behind a
    `DmaMemoryGate` the composition supplies. A sealed or read-only
    object is refused for device-read mappings too (DV-111). Tests:
    13 in `DmaPagePinTests`, 2 in `DmaPagePinBenchmarkTests`, 4 in
    `kernel/Tests/TarwinDeviceKernelTests/DmaPrepareTests.swift`.
  - This supersedes "`DmaMemoryPins` ... has no conformer outside
    tests" in the two entries above. **Standing:** no source outside
    the package's tests constructs a `MemoryDmaPins` or supplies a
    `DmaMemoryGate`, so no kernel pins a page for a device; and the
    package's tests are in no entry of the host-suite registry
    (section 34). It changes no status.

- Folded at 7798 (PD-085 to PD-088, the change of 7775; read, tests
  not run), DeviceKit.md section 15 (`Bluetooth`: "HCI transports over
  UART, USB, SDIO, PCIe", client "The Bluetooth service, which runs
  the host stack") with §4.2 (Bluetooth among "Every device driver",
  in user space). DeviceKit.md names the family and gives it no
  interface; `drivers/usb-bluetooth` gives it one and its first
  driver.
  - The family is `BluetoothFamily`
    (`drivers/usb-bluetooth/Sources/BluetoothTransport/Family.swift`):
    an endpoint with a description, counters and a wake, and a stream
    (`Wire.swift`), an Appendix A.4 ring pair of 64-byte records that
    carries HCI packets whole (PD-085). The driver is a transport and
    sends no HCI command of its own.
  - `UsbBluetoothDriver` (`Sources/UsbBluetooth/Driver.swift`) holds
    the client end of a `UsbDevice` ring session: one class request
    on the default endpoint for a command, one bulk transfer for a
    data packet, events and data cut out of their pipes by their HCI
    length fields (PD-087); a packet the controller did not take is
    reported lost on the stream (PD-086). `UsbBluetoothNodeDriver`
    (`NodeDriver.swift`) binds the device's node for a device of
    class E0/01/01 and the first interface's node inside a composite
    device (PD-088), and registers the endpoint. Its benchmark is
    `ScaleTests` (2 tests); the package has 37 tests in five files,
    against `UsbBluetoothSimulation` on the simulated xHCI
    controller.
  - Not in the specification, chosen by PD-085 to PD-088 and recorded
    here: the family's interface and stream wire, the loss report,
    backpressure by keeping receive transfers off the bus, and which
    node a class driver binds (DeviceKit.md 10.2 publishes a node for
    the device and one for each interface and leaves it open). No
    contradiction with Tarwin.md or DeviceKit.md was found.
  - **Gaps that stand.** No source outside the package names
    `BluetoothFamily`, `BluetoothTransportEndpoint` or
    `UsbBluetoothEnvironment`: there is no Bluetooth service, the
    environment conforms only in `NodeDriverTests.swift`, and no
    driver process hosts the node driver. Of the four transports
    DeviceKit.md section 15 lists, USB is the only one written (no
    UART, SDIO or PCIe transport). The package's own list ("Not
    written"): voice over the isochronous interface, remote wakeup,
    and controllers that need a vendor's firmware. Nothing has run
    against a physical controller or an emulator's. The package's
    tests are in no entry of the host-suite registry (section 34).
    It changes no status.

### §20 Storage — Partial

- §20.1: operations `tarwin-block/Sources/TarwinBlockWire/Records.swift:7`.
  §20.2: `tarwin-block/Sources/TarwinBlock/Queue.swift:282`, its index
  `QueueIndex.swift`, checked against the rule in
  `tarwin-block/tests/TarwinBlockTests/SchedulerModel.swift`.
- §20.3: `trfs/Sources/TRFS/EncryptedVolume.swift:86`, sector encryption
  `XtsSector.swift`; AES-256-XTS with the CPU's AES instructions
  `trfs/Sources/TRFSCpuAes/CpuAesXtsCipher.swift` over
  `trfs/Sources/TRFSAesAsm` (ST-051), compared with the portable cipher on
  x64 in `trfs/tests/TRFSTests/CpuAes.swift` and on aarch64 and rv64 under
  QEMU by `trfs/tests/CpuAesGuest/check.sh`; the kernel volume's path
  through scheduler and ring to
  a driver that receives only ciphertext, with a power cut at every device
  write, `trfs/Sources/TRFSBlock/BlockChannel.swift`,
  `trfs/tests/TRFSBlockTests/BlockVolume.swift`. §20.4: `trfs/Sources/TRFS/ScopedLookup.swift:17`,
  `NodeCapabilities.swift:427`.
- TRFS.md index: `trfs/Sources/TRFS/SnapshotIndex.swift`, held equal to the
  record chain in `trfs/tests/TRFSTests/SnapshotIndex.swift`; sector reads
  per operation in `trfs/tests/TRFSTests/IndexScaleBenchmarks.swift`.
- §20.5: wire operations, including extended attributes,
  `trfs/Sources/TarwinFsWire/Record.swift:6`, `:22`.
- TRFS write path: a file write is one transaction
  (`trfs/Sources/TRFS/SnapshotVolume.swift` `writeRange`, ST-053); namespace
  mutations take borrowed names (ST-054). A writable encrypted volume runs
  without a heap on aarch64 and rv64 under QEMU, on a memory disk, in
  `trfs/tests/CpuAesGuest/Volume.swift`.
- A writable encrypted volume on a block device, in a guest (ST-056):
  `sh trfs/tests/BlockGuest/check.sh` boots the volume, `TrfsEncryptedMedia`,
  `TrfsBlockChannel`, `BlockQueue` and the A.4 rings over a virtio-blk disk on
  aarch64 and rv64 in QEMU, three boots on one disk file (format and fill,
  mount and write, mount and check) with the swap extent found again and a
  frame swapped out and in. The driver (`trfs/tests/BlockGuest/Driver.swift`)
  is given ring records and DMA grants only and refuses an address outside
  them; the script searches the disk for the plaintext after every boot, and
  a control boot on `TrfsPlainBlockMedia` proves the search finds it.
  **Gap:** the driver runs in the guest's one address space and is polled; no
  guest runs it as a separate user-space process behind an IOMMU domain, and
  x64 is compiled but not booted.
- Re-read at 2443. §20.1: the operation set is complete in
  `tarwin-block/Sources/TarwinBlockWire/Records.swift:6` (read, write, flush,
  fua, discard, zero, zone, atomic). §20.2: the background share
  `Queue.swift:253` (`backgroundThrottled`); cancel reaches its operation
  through the ID index rather than the slab (sequence 2439). §20.3 rule 1:
  wrapped-key programming is a closure the caller supplies
  (`EncryptedVolume.swift:105` `programWrappedKey`); no storage driver under
  `drivers/` implements a wrapped-key keyslot. §20.5: exFAT, FAT, archive
  and read-only servers `trfs/Sources/{TarwinExFAT,TarwinFAT,TarwinArchive,TarwinReadOnlyFS}`.
  **Gap, §20.5:** no network file-system server.
- At 2448 (ST-053): a positional or scatter/gather file write of any size
  is one transaction published by one anchor (`TrfsVolume.writeRange`,
  `trfs/Sources/TRFS/FileData.swift`, `trfs/tests/TRFSTests/RangeWrite.swift`),
  replacing the page-at-a-time commit of ST-001.
- Swap file (ST-055, §13.7): reserved extents `TrfsVolume.reserveExtent`,
  `openExtent`, `readExtent`, `writeExtent` in
  `trfs/Sources/TRFS/SnapshotVolume.swift` (record and index tag 5,
  `SnapshotIndex.swift`), slots and the join with the swap ledger in
  `trfs/Sources/TRFS/SwapFile.swift`, tests and transfer counts in
  `trfs/tests/TRFSTests/SwapFile.swift`.
- Re-read caller by caller at 2557. The rules are present in `tarwin-block`
  and `trfs`; what joins them to threads and to memory is not:
  - §20.2 ("queued by the issuing thread's QoS"), closed in the packages
    (ST-058): `IoQos(threadQos:ioCeiling:)`
    (`tarwin-block/Sources/TarwinBlock/Issuer.swift`) is the thread's
    class under the job's `ioRank`; `TrfsBlockLink.issuer()` reports it
    and `TrfsBlockIO` stamps it on each command
    (`trfs/Sources/TRFSBlock/BlockVolume.swift`). `TrfsBlockChannel`
    (`BlockChannel.swift`) keeps the commands of several threads
    outstanding together, so the bypass, throttle and one-in-flight rules
    order kernel I/O. Tests `trfs/tests/TRFSBlockTests/Submitters.swift`,
    `tarwin-block/tests/TarwinBlockTests/Issuer.swift`. **Gap:** no
    device owner implements `issuer()` from a running thread and its
    job; the conformers are the test model, the guest check and the
    profile.
  - §20.3 ("Its pager supplies the pages of file memory objects"),
    closed in the package (ST-063): `KernelFileContext.acquireFileMemory`
    and `releaseFileMemory`
    (`trfs/kernel/Sources/TRFSKernel/KernelFileMemoryCalls.swift`) give
    the memory manager's file-backing boundary
    (`tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift:31`) a
    version of a File over its mounted volume from the table
    `KernelFileMemory`, and `KernelFilePageStore` is the `TrfsPageStore`
    that reads and writes those versions through the mount, under
    `TrfsFilePager` (`trfs/Sources/TRFS/FilePager.swift`). File calls
    flush written mappings first and end a version when they change the
    file. Tests `trfs/kernel/Tests/TRFSKernelTests/FileMemoryTests.swift`
    (File calls and faults over one mounted volume),
    `FileMemoryBenchmarkTests.swift` (16 against 65,536 mapped versions).
    **Gaps:** no image composes it: no `MemoryCallContext` conformer
    calls `acquireFileMemory`, and no machine implements
    `flushFileMemory` (write-protect, then `TrfsFilePager.flush`) or
    `FileFrames` outside the tests. A write mapping and File calls that
    change the same file are not page-coherent: the mapping keeps the
    version it was made of for pages it has cached, and whole pages are
    last-writer-wins on writeback; every byte written through either
    reaches the file. `withMount` does not nest, so a File call whose
    user buffer is an unfaulted file mapping of the same mount fails its
    copy instead of faulting the page in.
    Folded at 4230 (the change of 4227, ST-062; read, tests not run):
    the pager's page and lease records now index themselves, so a
    fault finds its page through a chain keyed by object and offset, a
    miss with no free slot takes the clean page released longest ago
    (`FilePager.swift:264`, `claim`), a dirty page is never evicted,
    `flush(object:)` (`:395`) visits that object's dirty pages only, and
    `abandon(object:)` (`:412`) drops the dirty pages nobody holds of a
    file version that can no longer be written back. Tests and the
    scale check (256 against 262,144 cached pages):
    `trfs/tests/TRFSTests/FilePagerCache.swift`. The gap is unchanged:
    the pager is constructed by tests and a benchmark only, and
    `abandon(object:)` has no caller outside its test.
  - §20.3 ("kernel objects derived through the security service
    (section 25.7)"), closed in the package (ST-057): `TrfsVolumeKey`
    (`trfs/Sources/TRFSKeys/VolumeKey.swift`) builds the media binding
    from a `FilesystemVolumeKey` and expands the cipher schedules inside
    `KernelKeyring.withStoragePair`
    (`tarwin-security/Sources/TarwinSecurity/Keyring.swift:417`), for the
    identity the mount states and no other. Tests
    `trfs/tests/TRFSKeysTests` (a volume keyed in one boot is mounted in
    the next from the same root; another epoch, partition or root does
    not mount it; no plaintext on the disk), `-no-allocations` on three
    targets `trfs/tests/KeysProfile/check.sh`. **Gap:** no image composes
    it; the callers are tests and the profile. See §25.7.
  - §20.4: the `Node` and `File` calls end at context protocols without a
    kernel conformer (§10, boundary protocols below).
- The entry the change of 3050 wrote above (§20.2, ST-058) was read
  against its sources at 3525 and stands as written, its gap included:
  `issuer()` is a requirement of `TrfsBlockLink`
  (`trfs/Sources/TRFSBlock/BlockChannel.swift:69`) whose default
  answers nil (`:74`), and its only other implementations are the
  profile compile and the test model
  (`trfs/tests/BlockVolumeProfile/Profile.swift:37`,
  `tests/TRFSBlockTests/Support.swift:116`). So in any composition that
  exists a volume's commands still carry the link's one class, and the
  class of a running thread under its job's `ioRank` reaches the queue
  only in tests. `TRFSBlock` is not in the kernel's module list
  (Overall 4).

- §20.4 at 3707 (ST-059, ST-060, package `trfs/kernel`, module
  `TRFSKernel`; folded at 3717; read, tests and the embedded check not
  run). The native kernel has an owner for the `Node`, `File` and
  `Watch` objects of mounted TRFS volumes: `KernelFileSpace`
  (`trfs/kernel/Sources/TRFSKernel/KernelFileSpace.swift:98`) keeps a
  header in the kernel object space and a record per object (volume,
  mount incarnation, object ID, rights, open mode), `create` (`:298`),
  `publish` (`:359`), `destroy` (`:386`, which releases a File's
  byte-range locks, ends its waiting locks and returns a Watch's
  queue) and `reclaim` (`:451`) after a grace period of the object
  space's read epoch; only the registered `Namespace` resource
  authorizes minting (`authorizesNamespace`, `:250`; §20.4 "the
  Namespace service mints `Node` handles with its `Namespace`
  resource"). Byte-range locks `lock`, `unlock`, `cancelLock` (`:551`,
  `:589`, `:609`); watch events are routed by (volume, mount, node)
  (`post`, `:710`) and a change that could not be routed makes every
  recursive watch of the mount report an overrun (`:736`).
  `KernelMount` (`KernelMount.swift:9`) bundles a volume, its
  `TrfsNamespace` and one operation's working storage. In TRFS,
  `forEachEntry(of:in:from:body:)`
  (`trfs/Sources/TRFS/SnapshotVolume.swift:534`) lists a directory from
  a cursor. **Gaps:**
  - The calls still end where they did. `NamespaceContext` and
    `FileIoContext`
    (`tarwin-syscall/providers/Sources/TarwinKernelCalls/NamespaceCalls.swift:32`,
    `FileIoCalls.swift:26`) have no conformer in `TRFSKernel` or in any
    kernel source: the first is implemented by the user-trap probe and
    host tests, the second by host tests only (boundary protocols
    below). The module is an object store with locks and event queues;
    nothing in it resolves a name, reads a file or answers a call, so
    "name resolution happens only relative to a `Node`, never escapes
    it" is `TrfsNamespace`'s (`trfs/Sources/TRFS/ScopedLookup.swift`),
    reached through `KernelMount` by no source yet.
  - No source outside the package's tests constructs a
    `KernelFileSpace` or a `KernelMount`, and `build-kernel.sh` does
    not list the module (it lists `TRFS` and `TarwinFsWire`).
  - The cursor of a snapshot answered from the record chain counts
    entries (`SnapshotVolume.swift:540` to `:545`), so resuming walks
    past every entry already returned and a listing read in k calls
    costs k walks; ST-060 states it, and an indexed snapshot resumes
    with one index descent.
  - §20.5: no object here stands for a node of a file-system server;
    the record's key is a TRFS volume and object ID.
  - The specification named no `Watch` in §20.4 or §20.5 until this
    round, while §31 sends the Namespace row's `Watch` objects to
    §20.4; corrected (TW-040, see Corrections). The implementation
    agrees with the added sentence: a watch is keyed to one node and
    only watches with the `Recursive` mask take a subtree event.
- Folded at 4111 (the change of 3999; read, tests not run), §20.4: the
  first gap above ("The calls still end where they did") is closed in
  the package. `KernelFileContext` conforms to `NamespaceContext`
  (`trfs/kernel/Sources/TRFSKernel/KernelNamespaceCalls.swift:29`) and
  to `FileIoContext` (`KernelFileIoCalls.swift:20`) over
  `KernelCallContext` and a `KernelFileSpace`
  (`KernelFileContext.swift:148`, `:158`), so the name and file calls
  run from a handle to a mounted TRFS volume through `KernelMount` and
  `TrfsNamespace`; `Tests/TRFSKernelTests/FileContextTests.swift` with
  `FileContextBenchmarkTests.swift`. **Gaps that stand:** nothing
  outside `trfs` constructs `KernelFileContext` or `KernelFileSpace`
  (no kernel composition mounts a volume or hands a process a `Node`),
  and the volumes of the tests are in memory, not behind a block
  device's rings.
- Re-read clause by clause, caller by caller, at 4484 (last at 2557).
  Nothing in section 20 has become reachable from a kernel: the linked
  kernel's module list
  (`tessera/build/tarwin-kernel/build-kernel.sh:133`, `:134`, `:139`,
  `:140`) compiles `TarwinBlockWire`, `TarwinBlock`, `TarwinFsWire` and
  `TRFS`, and no source of `tessera/build/tarwin-kernel/Sources/TarwinKernel`
  imports any of them; `TRFSBlock`, `TRFSKeys`, `TRFSCpuAes` and
  `TRFSKernel` are not in the list. What is new in this reading:
  - §20.1 ("Storage drivers (NVMe, UFS, virtio-blk, USB mass storage)
    register block devices with the kernel through block rings"): the
    four drivers exist and each decodes `BlockRequest` records
    (`drivers/nvme/Sources/NVMeDriver/Controller.swift:166`,
    `drivers/ufs/Sources/UFSDriver/Controller.swift:185`,
    `drivers/usb-storage/Sources/USBMassStorage/BlockService.swift:39`,
    `drivers/virtio/Sources/VirtioBlockService/Service.swift:71`).
    **Gap:** registration is the argument list of `BlockQueue.init`
    (`tarwin-block/Sources/TarwinBlock/Queue.swift:173`: limits, queue
    count, depth); no call, device operation or DeviceKit message
    carries a driver's `BlockLimits` and queue count to the kernel, and
    outside tests a `BlockQueue` is made only inside `PortBlockQueue`
    (`PortBlockQueue.swift:65`), itself made only by the host harness
    `drivers/virtio/Tools/BlockQTest`.
  - **Gap, §20.1 ("one ring pair per hardware queue", as corrected by
    TW-041):** every driver registers one queue. NVMe requests "a
    single pair" of I/O queues and polls it (`Controller.swift:4`,
    `:138`), UFS is "One polled, serially owned block queue"
    (`Controller.swift:86`), USB mass storage completes on queue 0, and
    the virtio service takes the queue as a parameter while
    `VirtioGuest` negotiates no multi-queue feature (no match for it in
    `drivers/virtio/Sources/VirtioGuest/Block*.swift`). The scheduler's
    per-queue state (`queueCount`, one ready tree per queue) is
    exercised with more than one queue only by its tests.
  - **Gap, §20.1 ("zone operations on zoned devices, and atomic writes
    where the device supports them"):** the operations exist in the
    wire and the scheduler (`BlockOp.zone`, `.atomic`,
    `tarwin-block/Sources/TarwinBlockWire/Records.swift:7`; the limits
    `atomicUnit` and `zoneBlocks`, `:184`), and no driver states either
    limit, so each reports them unsupported: the four `BlockLimits`
    constructions (`NVMeDriver/Controller.swift:130`,
    `UFSDriver/Controller.swift:7`, `USBMassStorage/BlockService.swift:21`,
    `VirtioBlockService/Service.swift:95`) leave both at zero, and no
    driver has a case for either operation. Per driver, of the eight
    operations: NVMe does read, write, flush, forced-unit-access,
    write-zeroes and discard; UFS read, write, flush and
    forced-unit-access where the unit reports it (discard and
    write-zeroes are stated unsupported, `Controller.swift:9`); USB
    mass storage read, write, flush, forced-unit-access and discard;
    virtio-blk read, write, flush, discard and write-zeroes, with
    forced-unit-access stated unsupported (`Service.swift:97`).
  - §20.1 ("The block layer issues reads, writes, flushes,
    forced-unit-access writes, discards, write-zeroes"), ST-068: the
    one issuer of block commands in a kernel package is `TrfsBlockIO`.
    It issues reads, writes and flushes (`transfer`, `flush`,
    `trfs/Sources/TRFSBlock/BlockVolume.swift`), one forced-unit-access
    write per published anchor on a device that states it
    (`transferDurable`, `:81`; called by `TrfsVolume.publish`,
    `trfs/Sources/TRFS/SnapshotVolume.swift:213`) and discards
    (`discard`, `:96`): of every sector after the anchors at format
    (`SnapshotVolume.swift:228`) and of the swap extent once per boot
    (`TrfsSwapStore.discardAll`, `trfs/Sources/TRFS/SwapFile.swift:48`).
    Held by `testAnAnchorIsOneForcedUnitAccessWriteWhereTheDeviceHasOne`,
    `testFormatAndTheSwapExtentTellTheDeviceWhatIsFree` and
    `testPowerCutWithForcedUnitAccessAnchorsRemountsTheLastAcknowledgedState`
    (`trfs/tests/TRFSBlockTests/BlockVolume.swift`), run at 7683.
    - **Gap:** no kernel package issues a write-zeroes; ST-068 (f)
      states why TRFS 1 has no use for one. `discardAll` has no caller
      outside tests, because no kernel image mounts a volume or opens
      its swap extent (the composition gap of this section).
    - Read against its sources at 7724 (tests not run here); it
      stands. `formatBlank` tells the device of every sector after
      the anchors in one command
      (`trfs/Sources/TRFS/SnapshotVolume.swift:228`,
      `TrfsBlockIO.discard`, `trfs/Sources/TRFSBlock/BlockVolume.swift:96`),
      whatever the device's limit on one discard; the result is
      ignored, as an advisory operation's may be. Both encrypted
      media pass a discard through unchanged
      (`trfs/Sources/TRFS/EncryptedVolume.swift:108`, `:173`), so the
      device learns which sectors of an encrypted volume are free;
      neither `TRFS.md` nor ST-068 says whether that is intended. The
      change added to `tessera/roadmap/TRFS.md` that a forced-unit-access
      write of the anchor is its write and flush, that a formatter may
      discard every sector after the anchors, that no sector a
      snapshot names is ever discarded, and that a writable mount may
      discard the swap extent; the code agrees with each.
  - §20.2 ("`Background` I/O is throttled to a share of device
    bandwidth that rises when the device is idle and falls when
    foreground I/O is pending"): the share is measured over contended
    work in a bounded window (ST-064). A completed transfer is counted
    (`accountCompletion`, `tarwin-block/Sources/TarwinBlock/Queue.swift:441`)
    only if the other side had scheduled work while it was in flight
    (the stamp taken at issue, `QueueIndex.swift:258`, `:261`), and both
    counters are halved when the counted blocks reach `shareWindow`
    (`Queue.swift:184`, 64 MiB). Held by
    `testCompletionsUnderContentionFeedTheShare`,
    `testBackgroundAloneIsNotHeldAgainstItWhenForegroundReturns`,
    `testForegroundAloneGivesBackgroundNoCredit`,
    `testAnOvershootIsForgottenInBoundedForegroundWork` and
    `testTheWindowDecaysWithoutLosingTheShare`
    (`tests/TarwinBlockTests/Queue.swift:215` to `:310`), and through
    the completion-port path by
    `testPortCompletionsFeedAdaptiveBackgroundThrottle`
    (`tests/TarwinBlockTests/PortBlock.swift`). Before sequence 4868
    the counters were lifetime counts halved only at 2^32 blocks, which
    this audit recorded as a defect. "Foreground" is `UserInitiated`
    and above (`QueueIndex.swift:160`): pending `Default` work does not
    throttle Background, which the specification's sentence leaves
    open.
  - §20.2 target ("a `UserInteractive` 4 KiB read waits at most one
    in-flight request per queue behind lower classes"): held by
    `testAtMostOneIssuedLowerClassPrecedesInteractiveRead`
    (`tests/TarwinBlockTests/Queue.swift`) and the rule of
    `SchedulerModel.swift`, on the scheduler alone; no device, so no
    measured wait.
  - §20.3 rules 1 to 3: unchanged. `programWrappedKey`
    (`trfs/Sources/TRFS/EncryptedVolume.swift:105`) is still a closure
    no source outside tests supplies, and no driver under `drivers/`
    has a keyslot (no match for a wrapped key or inline encryption in
    any driver source), so rule 2 is the only path that exists and rule
    3 holds because no driver interface takes a key. Outside tests,
    `TrfsEncryptedMedia` is constructed only by the host harness
    (`BlockQTest/NVMeVolume.swift:125`), and `TrfsFilePager`,
    `TrfsVolumeKey`, `TrfsBlockChannel`, `KernelFileSpace`,
    `KernelFileContext` and `KernelMount` by nothing.
  - §20.4 ("A `Watch` is made from a `Node` handle under that handle's
    rights and reports changes to that node, or to its subtree where
    the handle allows traversal"): present in the package. A recursive
    mask is refused for a node handle without `Traverse`
    (`trfs/Sources/TRFS/NodeCapabilities.swift:485`) and the watch call
    of the kernel context goes through it
    (`trfs/kernel/Sources/TRFSKernel/KernelNamespaceCalls.swift:399`).
    "no `..` above it, symbolic links resolved inside it": an ascent
    above the starting node and an absolute link target both end the
    walk as an escape (`trfs/Sources/TRFS/ScopedLookup.swift:109`,
    `:134`).
  - §20.5, the kernel side, not described in this entry before:
    `FsRingSession` (`trfs/Sources/TRFS/FsRingSession.swift:37`) owns a
    volume's A.4 pair and the request-exclusive shares, and
    `MountedRead` and `MountedWrite` (`MountedRead.swift:25`,
    `MountedWrite.swift:15`) carry one positional read or write of an
    open `File` to the server through a private staging share and
    complete it on the caller's port. **Gaps:**
    - Folded here (ST-065, ST-066): the kernel presents a server's
      volume as `Node`, `File` and `Watch` objects. `ServerVolume`
      (`trfs/Sources/TRFS/ServerVolume.swift`) issues `lookup`,
      `getAttributes`, `readLink` (through `MountedLookup`, the
      `ScopedWalk` rule TRFS volumes use), `readDirectory`, `create`,
      `remove`, `rename`, `read`, `write`, `setAttributes`, `sync` and
      `statFileSystem`, one request at a time, granting its two stages
      for that request only and checking every answer;
      `ServerNamespace.swift` applies `TrfsNamespace`'s own rights
      rules before the server is asked; `TRFSKernel` routes the Node,
      File and Watch calls of a handle whose volume is a server's
      (`trfs/kernel/Sources/TRFSKernel/KernelServerCalls.swift`,
      `FileCallMachine.withServer`). Tests:
      `trfs/hosted/trfs-hosted/tests/TRFSHostedTests/ServerVolumeTests.swift`
      (against the host-folder server) and
      `trfs/kernel/Tests/TRFSKernelTests/ServerVolumeCallTests.swift`
      (through the system calls). **Gaps:** the wire removes one name
      and names no parent in a change, so a recursive delete of a
      non-empty directory, an exchange rename, `Node.setAttributes`,
      `File.allocate` and `File.clone` answer unsupported on a server
      volume, and a recursive watch is told to rescan; changes a server
      makes by itself reach no watch (the wire's `watch` operation is
      not asked); the engine is synchronous under the mount's lock (the
      caller waits for the server), where `MountedRead`/`MountedWrite`
      complete a read or write on the port later; the kernel
      composition does not yet supply `withServer` with a mounted
      server.
    - Folded here (ST-067): "and caches their data in memory objects".
      A `File` of a server volume carries `Map`;
      `KernelFileContext.acquireFileMemory` gives its mapping a
      `KernelFileMemory` version sized by the server's `getAttributes`,
      and `KernelFilePageStore` (the store behind `TrfsFilePager`) reads
      a faulted page from the server and writes a changed one back,
      never past the server file's end. Tests:
      `trfs/kernel/Tests/TRFSKernelTests/ServerFileMemoryTests.swift`.
      **Gap:** A.5 has no snapshot, so a page an old version had not
      cached shows the server's file as it is at the fault.
      Read against its sources at 7431; it stands
      (`KernelFileMemoryCalls.swift:17`, `acquireFileMemory`; decision
      ST-067 (a) to (e)). Tests not run here.
    - No source outside tests constructs an `FsRingSession`
      (`FsChannel` is made at `FsRingSession.swift:50` only).
    - The servers (`TarwinReadOnlyFS/Server.swift:68` to `:117`) answer
      `lookup`, `read`, `readDirectory`, `getAttributes`,
      `statFileSystem`, `readLink`, `flush` and `sync`, refuse every
      change as read-only and answer `watch` and the extended-attribute
      reads as unsupported: exFAT and archive volumes are read-only.
      The host-folder server of `trfs/hosted` was not read. There is
      still no network file-system server.
    - FAT removable media can be written since ST-069:
      `trfs/Sources/TarwinFAT/FileSystem.swift` (`FatFileSystem`:
      FAT12, FAT16, FAT32, long names; create, remove, rename, write,
      append, resize, sync, statistics) behind `FatFileServer`
      (`FileServer.swift`, the generic ring loop `FsRequestServer` in
      `TarwinReadOnlyFS/Server.swift`). Tests
      `trfs/tests/FATTests/Writable.swift` (parity with dosfstools and
      mtools, power cut at every device write, through `ServerVolume`)
      and `WritableScale.swift` (16 GiB volume).
      **Gap:** exFAT is still read-only. The server is not started by
      anything: no process launcher or media hotplug path mounts a
      partition with it. A cut inside a rename to a new name leaves
      both names (the format has no journal).
  - The specification was corrected here: §20.1 said "block rings, one
    per hardware queue" where §19.5 and Appendix A.4 have a ring pair
    (TW-041, see Corrections).

### §21 Networking — Partial

- §21.1: SACK, RACK, AccECN, congestion controls, neighbor discovery and
  SLAAC (`tarwin-net/Sources/TarwinNet/NdRuntime.swift:1`), offloads
  (`UdpOffload.swift:5`).
- §21.2: registered receive buffers `Receive.swift:36`.
- §21.3 rule 1: entitlement checks `NetWorker.swift:445`.
- §21.5: departure-time queueing `InterfaceTx.swift:112`.
- §21.3 rule 2: per-application interface policy
  `tarwin-net/Sources/TarwinNet/ApplicationPolicy.swift` (NET-027); filters
  run on the packet-filter hook chain (NET-026); endpoint group membership
  drives IGMP/MLD reports through the worker (NET-028).
- §21.2 zero-copy stream send: large stream spans transmit from pinned
  caller memory `tarwin-net/Sources/TarwinNet/StreamZeroCopy.swift` (NET-029).
- Gaps: the hosted composition does not yet supply
  `EndpointCallContext.callerApplication()`, so its endpoints are all
  application 0; §21.6 targets are unmeasured. `TarwinNet` is not in the
  kernel image: only the files named by `tarwin-net/check-kernel-profile.sh`
  compile with `-no-allocations` (NET-036); the rest still allocate.
  At 2534 (NET-037) the gate `tarwin-net/check-kernel-profile.sh:13` holds
  27 of the module's 74 files, with `WordMap` (a fixed open-addressed map
  in owner-supplied words) under the multipath token counts and the accept
  list.
  At 2500 (second tranche) that is 16 of the module's 72 files: the first
  twelve plus `TcpSegment`, `TcpReset`, `TcpReceiveCoalescing` and
  `TcpFastOpen`. The script also refuses array, dictionary, set and class
  types in a converted file. The connection, the worker, the interfaces
  and the endpoints are among the 56 not converted.
  At 2512 (third tranche) the set is 22 of 73 files, adding `IpHeader`,
  `UdpOutput`, `RawOutput`, `Icmp`, `IcmpGeneration` and
  `TcpSegmentation`.
- Re-read at 2443. §21.1: BBRv3 `BbrControl.swift`, CUBIC
  `CubicControl.swift`, accurate ECN `AccEcn.swift`, Multipath TCP with
  coupled control `LiaControl.swift`, `MpScheduler.swift`, ARP and neighbor
  discovery behind `EthernetLink.swift` (NET-030). §21.3 rule 3: tunnel
  endpoints `NetWorker.swift:29`. §21.4: receive-side scaling
  `NetInterface.swift:159`, VLAN `EthernetLink.swift:4`, and receive
  coalescing, where a driver's merged TCP run reaches its stream once as one
  segment (`TcpReceiveCoalescing.swift`, NET-035, sequence 2438). §21.5:
  per-flow finish times and departure times `InterfaceTx.swift:48`, `:101`.
- `NetInterface.swift:163` (`rssIndirection: [Int]?`) is one of the
  allocating containers that keep `TarwinNet` out of the kernel profile
  (§1.4 rule 1, Overall 1).
- At 2645 (NET-042, landed at 2626), §21.4 ("one ring pair per hardware
  queue, receive-side scaling") with §8.2: input
  staging is `RssLanes` (`tarwin-net/Sources/TarwinNet/RssIngress.swift`),
  in words its owner supplies: frame records in per-queue lists with a
  bitmap for the round-robin turn, bounded, refusing with `.full`.
  `RssIngress.swift` is now in the list `tarwin-net/check-kernel-profile.sh:13`
  compiles as allocation-free Embedded Swift. Still outside that list:
  `NetInterface.swift` (the line above), so an interface with an
  indirection table is not a kernel-profile value, and the array-taking
  `RssIngress` of `LegacyArrayForms.swift` is what the package's other
  sources still call.
- At 2557 (NET-038, landed at 2553) the gate
  `tarwin-net/check-kernel-profile.sh:13` holds 28 of the module's 75
  files: `FlowTable` joins them (connection slots and the keyed tuple index
  in owner-supplied words, under `ConnectionTable.swift`).
- Closed at 2693 (NET-044, see the re-read at 2695 below). §21.5
  ("Endpoint traffic carries the QoS of the thread that
  created it"), as read at 2557: the transmit queue acts on a per-packet
  `background` mark (`tarwin-net/Sources/TarwinNet/InterfaceTx.swift:159`)
  and the pump keeps the mark per connection (`NetPump.swift:357`,
  `add(_:background:)`). The one place a stream is added
  (`NetWorker.swift:1571`) leaves it at its default, false, and the
  endpoint calls never pass it for datagrams
  (`EndpointCalls.swift` has no use of it). `EndpointCallContext`
  (`EndpointCalls.swift:10`) has accessors for the caller's entitlements
  and application and none for its thread's class, so the mark has no
  source: no endpoint's traffic is ever `Background`.
- At 2594 (NET-040, landed at 2578), §21.1 ("The kernel implements IPv6
  and IPv4"; fragments are not named by the section): reassembly is
  `IpReassembly` (`tarwin-net/Sources/TarwinNet/IpReassembly.swift`), in
  words the owner supplies, with overlap found in bitmaps and a datagram
  with any inexact overlap discarded. It joins the kernel-profile gate:
  `tarwin-net/check-kernel-profile.sh:13` now names 30 of the module's 75
  files. The worker still reaches it through the allocating wrapper
  `IpReassembler` (`LegacyArrayForms.swift:964`, held by
  `NetPump.swift:156`), so the receive path is among the 45 files not
  converted and `TarwinNet` stays out of the kernel image.
- At 2620 (NET-041, landed at 2617), §21.1 ("neighbor discovery and
  ARP"):
  the neighbor cache is `NeighborCache`
  (`tarwin-net/Sources/TarwinNet/Neighbors.swift:293`), in storage its
  owner supplies, found through a keyed table and serviced from a
  deadline heap (`startService`, `serviceNext`, `:546`, `:560`), with no
  scan per packet; `Neighbors` is in the list of files
  `check-kernel-profile.sh` compiles without allocation. The module as
  a whole still does not: the kernel build at 2604 excludes `TarwinNet`
  on `ApplicationPolicy.swift:66`, `DatagramEgress.swift:44` and
  `LegacyArrayForms.swift:333` (Overall 1), so the linked kernel has no
  network stack.

- At 2662 (NET-043), §21.3 rule 3 with §27.3 and §8.2: a packet-filter
  invocation's context is a view of the frame where it lies
  (`tarwin-net/Sources/TarwinNet/PacketFilter.swift:39`,
  `packetFilterFacts` `:90`), and `PacketFilter.swift` is now among the
  files `check-kernel-profile.sh:13` compiles without allocation. The
  worker that opens the view still holds frames as arrays
  (`NetWorker.swift`, `LegacyArrayForms.swift`, both outside that list),
  and no attachment reaches the chain from a system call (§27.4 rule 2,
  see section 27).

- Re-read clause by clause at 2695, with the change of 2693 (NET-044).
  - §21.5 ("Endpoint traffic carries the QoS of the thread that created
    it: `Background` traffic yields to other traffic on congested
    links"): `Endpoint.create` asks the composition once
    (`EndpointCallContext.callerIsBackground`,
    `tarwin-net/Sources/TarwinNet/EndpointCalls.swift:22`, used at `:211`)
    and the worker keeps the answer for the endpoint's lifetime
    (`NetWorker.swift:601`, `:616`); datagrams, raw packets, stream
    segments, a listener's replies and the streams it establishes carry
    it (`:1015` to `:1045`, `:2287`, `:2394`, `:2573`). The transmit queue
    finds congestion itself: `InterfaceTxQueue.backlogged`
    (`InterfaceTx.swift:72`) is set when the ring refuses a due packet,
    and while it holds a `Background` packet is chosen only when no other
    packet is due (`:168`). **Gap:** the protocol's default answer is
    false (`EndpointCalls.swift:86`) and the one conformer that overrides
    it is the test double
    (`tarwin-net/tests/TarwinNetTests/EndpointCalls.swift:76`); no
    composition reads a thread's QoS class (§12.1) for it, so outside the
    tests no endpoint is `Background`.
  - §21.5 ("pacing from departure times set by congestion control,
    which QUIC in user space uses through a per-packet transmit time"):
    closed in the kernel by decision NET-047. A datagram send with flag
    bit 2 gives its transmit time in the first buffer of the message
    (`EndpointCalls.swift` `takeTransmitTime`; `DatagramSend.swift`
    `DatagramSource`), and `NetPump.sendDatagram` and `scheduleDatagram`
    schedule the flow's pacer from it. LibTessera names the bit and the
    value (`SendFlags.transmitTime`, `TransmitTime`,
    `libtessera/Sources/LibTesseraNative/Network.swift`, LT-024); the
    interface document still does not: see open question 16. **Gap:** the
    entry check in front of the network stack still refuses the bit:
    `TarwinKernelCalls.EndpointIoCalls` admits only send flags 0 to 3
    (`tarwin-syscall/providers/Sources/TarwinKernelCalls/EndpointIoCalls.swift:105`,
    `flags & ~3 == 0`), so in a kernel composed with that provider a timed
    send is an invalid argument before `tarwin-net` sees it. LibTessera's
    tests show the words of a timed send behind an entry that admits the
    flag (`libtessera/Tests/LibTesseraNativeTests/Support.swift`
    `SendGate`).
  - §21.5 ("fair queuing per flow") against the workspace rule that no
    operation scans: each dispatch walks every flow slot of the queue to
    pick the packet with the least finish time
    (`InterfaceTx.swift:149`, `for f in flows`), so one packet's dispatch
    costs the queue's flow capacity, not the number of flows with a due
    packet. Recorded as a cost that grows with configuration; the section
    states no bound.
    Closed at 2713 (NET-045): flows and packets are found by hash chains
    kept in the two slabs, and each flow's head sits in one of three heaps
    (not yet due, due, due `Background`), so a dispatch costs the logarithm
    of the flows with a packet waiting.
    `tests/TarwinNetTests/InterfaceTxScale.swift` checks the order against
    the plain scan and measures the cost at 100,000 waiting flows.
  - §21.1: TCP timestamps and window scaling are negotiated in
    `TcpListener.swift:402` and the option forms of
    `LegacyArrayForms.swift:174`; RACK-TLP is `TcpConnection.swift:327`,
    `:332` (RFC 8985); L4S is `PragueControl.swift` with the ECT(1) mark
    of `AccEcn.swift:12`; multicast membership is `GroupMembership.swift`
    (IGMP and MLD, `GroupMembershipTable`, in the kernel-profile list). The option forms and the connection are in files
    outside the kernel-profile list.
  - §21.3 rule 1: the bits are `NetWorker.networkClient`, `networkServer`
    (`NetWorker.swift:1321`, `:1322`), `networkRaw` (checked at
    `EndpointCalls.swift:202`) and `networkVpn` (`NetWorker.swift:674`).
    `tessera.network.local` is the literal `1 << 3` at
    `EndpointCalls.swift:204`, not a named constant.
  - §21.3 rule 2 ("which interfaces an application may use"): a worker
    serves one interface, so the policy is a set of applications barred
    from it (`ApplicationPolicy.swift:21`, `denied`), installed with a
    `NetworkAuthority` made only from the registered `Network` resource
    (`:9`). The state is Swift sets and dictionaries, one of the three
    files that keep `TarwinNet` out of the kernel image (Overall 1).
  - §21.4: `InterfaceKind` has two cases, `hardware` and `loopback`
    (`NetInterface.swift:27`); Ethernet, Wi-Fi, cellular, USB and
    virtio-net are not distinguished by the stack, which matches "the
    kernel sees interfaces". A policy such as the section's own example,
    "no cellular data" (§21.3 rule 2), therefore depends on the network
    service knowing which worker serves a cellular interface; the kernel
    holds no such fact.
  - `check-kernel-profile.sh:13` names 33 of the module's 75 files at
    2695.
  - §21.6: still unmeasured; the three targets need a kernel that runs
    the stack on the reference devices.
- At 2721, §21.1 (the stack in the kernel) against §34.2: a segment for
  no connection was offered to every registered listener. The listeners
  are now chained per local port (`NetPump.swift:234` to `:242`) and the
  segment walks its destination port's chain only;
  `tests/TarwinNetTests/NetPumpBenchmarks.swift:61` measures one listener
  alone and among 20,000 on other ports. The chains are Swift
  dictionaries, like the listener table before them, so this changes
  nothing in what keeps `TarwinNet` out of the kernel image. Not run for
  this audit.

- At 2839, the change of 2829 (NET-046), §21.1 (MPTCP) against §8.1
  rule 2: the MPTCP option codecs, the token and IDSN derivations and
  the HMACs (`tarwin-net/Sources/TarwinNet/Mptcp.swift`) read and write
  packet views and inline values; the array forms the session code
  still calls are in `LegacyArrayForms.swift`.
  `tarwin-net/check-kernel-profile.sh:13` names 34 of the module's 75
  files; run here at 2839, it compiles them with `-no-allocations` for
  the three targets. The module as a whole still does not (Overall 1):
  the MPTCP session, the connection, the pump and the worker are not
  converted (`tarwin-net/AUDIT.md`, "Kernel profile").
- Folded at 3028 (NET-048, the change of 2974; read, the script not
  rerun). §8.1 rule 2: the receive ring's queues are indexed in their
  slab (`tarwin-net/Sources/TarwinNet/RxRing.swift`) and the MPTCP
  handshake reads and writes packet views (`MpHandshake.swift`);
  `check-kernel-profile.sh:14` now names 37 files, with `InterfaceTx`,
  `MpHandshake` and `RxRing` added. The module as a whole still does
  not compile with `-no-allocations`: the kernel build's README names
  `TarwinNet` as the one module that needs `TARWIN_KERNEL_PARTIAL=1`.
- Folded at 3525 (NET-049, the change of 3087; read, the script not
  rerun). §8.1 rule 2 and §21.4: an interface is an inline value
  (`InterfaceRegistration`, with the name as at most 32 bytes held
  inline) and its addresses a dense list in owner-supplied words, at
  most 64 an interface (`InterfaceAddressList`,
  `tarwin-net/Sources/TarwinNet/NetInterface.swift`);
  `check-kernel-profile.sh:14` names 38 files with `NetInterface`
  added. §21.4 bounds neither an interface's name nor its addresses and
  §32 has no row for them; NET-049 records both bounds as choices. The
  module as a whole still does not compile with `-no-allocations`
  (`tarwin-net/AUDIT.md`, "Kernel profile"), so the entry above stands.
- Folded at 4111 (NET-050 and NET-051, the change of 3950; read, tests
  not run): `ApplicationPolicyTable`
  (`tarwin-net/Sources/TarwinNet/ApplicationPolicyTable.swift:25`) and
  `RouterDiscoveryTable` (`RouterDiscovery.swift:178`) keep their state
  in the owner's words and are in the list of 40 files
  `tarwin-net/check-kernel-profile.sh` compiles without allocation
  (line 14), of the module's 76. Neither table has a user outside the
  package. **Gaps that stand:** the module as a whole does not compile
  in the kernel profile, so the linked kernel has no network stack
  (Overall 1; the kernel build of 3778 excluded it on 918 diagnostic
  lines, the first in `ApplicationPolicy.swift:66`,
  `DatagramEgress.swift:45` and `LegacyArrayForms.swift:333`, and it was
  not built again here after 3950); and NET-050 and NET-051 are recorded only in
  `tarwin-net/AUDIT.md`, with no row in `docs/decisions.md` (§1.4
  rule 1).

- §21.4 at 4400, found by the fuzzer (FZ-021, the change of 4349; read
  here in the source). `submitFrame` writes a transmit frame's checksum
  start at bytes 8 and 9 of the twelve-byte virtio-net header and the
  checksum offset at bytes 10 and 11
  (`drivers/virtio/Sources/VirtioGuest/Net.swift:137` to `:140`). Virtio
  1.2 section 5.1.6 has `csum_start` at byte 6, `csum_offset` at byte 8
  and `num_buffers` at bytes 10 and 11. A device told `NEEDS_CSUM`
  reads a start of zero and takes the real start as the offset, so a
  frame sent with checksum offload ("the offloads the hardware has
  (checksum", §21.4; the virtio-net of §24.3 is "Multi-queue with
  offloads") leaves with its checksum in
  the wrong bytes or is dropped. Recorded by
  `conformance/fuzz/README.md` ("Open findings",
  `transmit-header-differs-from-layout`) with a replayable seed and
  held as a known issue by
  `conformance/fuzz/tests/VirtioFuzzTests/VirtioFuzzTests.swift:40`.

- Folded at 4705 (NET-053, the change of 4635; read, tests not run),
  §21.1 (ARP and neighbor discovery) with §8.2: `NeighborRuntime`
  (`tarwin-net/Sources/TarwinNet/NdRuntime.swift:21`) drives one
  interface's `NeighborCache` and `RouterDiscoveryTable` as a value over
  its owner's storage, each frame written into the owner's buffer and
  handed to `emit` before the call returns; `NdRuntime.swift` joins the
  files `tarwin-net/check-kernel-profile.sh:14` compiles without
  allocation, now 42 of the module's 76. The class `NdRuntime`
  (`LegacyArrayForms.swift:2114`) is the allocating form over it.
  **Gap that stands:** no source outside the package's tests constructs
  either, and the module as a whole is still outside the kernel profile
  (the entry at 4581 above).
- Folded at 4824 (NET-054, the change of 4770; read, tests not run),
  §21.1 ("Multipath TCP"): `MpSendStream` and `MpReceiveStream`
  (`tarwin-net/Sources/TarwinNet/MptcpData.swift:55`, `:576`) hold the
  connection-level send and receive data in a ring and words their
  owner supplies; `MptcpData.swift` joins the files
  `tarwin-net/check-kernel-profile.sh:14` compiles without allocation,
  now 43 of the module's 76. `MpSendPlane` and `MpReceivePlane`
  (`LegacyArrayForms.swift:2257`, `:2361`) are the allocating forms over
  them. **Gap that stands:** the only sources that name either stream
  are those two forms, and the module as a whole is still outside the
  kernel profile.
- Folded at 5046 (NET-055, the change of 4961; read, tests not run),
  §21.1 ("Multipath TCP"): the session scheduler is `MpSendSchedule`
  over one `MpScheduleStorage` of its owner's
  (`tarwin-net/Sources/TarwinNet/MpScheduler.swift:52`, `:32`): the
  send stream of NET-054, the coupled congestion state and two flight
  words a subflow, with a subflow beyond the storage refused. A
  subflow's flight now falls by the payload of the chunk its own TCP
  acknowledged; the scheduler it replaces kept a table from data
  sequence to size that any subflow's acknowledgment emptied (the
  decision's own account of the defect). `MpScheduler.swift` joins the
  files `tarwin-net/check-kernel-profile.sh` compiles without
  allocation, now 44 of the module's 76; `MpScheduler`
  (`LegacyArrayForms.swift:2423`) is the allocating form over it.
  **Gap that stands:** `MpSendSchedule` is named by that form alone, no
  source outside `tarwin-net` names either, and the module as a whole
  is still outside the kernel profile.

- Folded at 5719 (NET-056, the change of 5700; read, tests not run),
  §21.1 ("Multipath TCP"): the session is `MpSessionTable`
  (`tarwin-net/Sources/TarwinNet/MpSession.swift:44`), a value over
  records of five words in storage its owner supplies: subflows, local
  address identifiers, addresses observed and advertised, and withdrawn
  addresses. A subflow the words cannot hold is refused; a withdrawal
  that cannot be remembered makes every address count as withdrawn, so
  a join then needs the exact port of a live subflow or of an
  advertisement; a join nonce is the number of the draw under a keyed
  permutation (`drawNonce`, `:244`), so none is kept. The session it
  replaces kept every nonce and every observed and withdrawn address in
  collections that grew for the life of a connection the peer controls
  (the decision's own account). `MpSession.swift` joins the files
  `tarwin-net/check-kernel-profile.sh` compiles without allocation, now
  45 of the module's 76; `MpSession`
  (`LegacyArrayForms.swift:2602`) is the growing form over it and is
  what `MpPipe` and `NetPump` still hold (`MpPipe.swift:17`,
  `NetPump.swift:1271`). **Gap that stands:** `MpSessionTable` is named
  by that form alone, no source outside `tarwin-net` names either, and
  the module as a whole is still outside the kernel profile.
- Re-read at 5751, clause by clause, caller by caller (last re-read at
  2695; read, no test was run for this
  entry). What composes the stack first, because every clause below
  depends on it: one program constructs a `NetWorker`, the hosted
  kernel (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:113`,
  one worker, interface 1), and its frames are looped back to itself
  ("Until a real driver bridge exists", the comment of
  `serviceNetwork()` there). The linked kernel excludes `TarwinNet`
  (`tessera/build/tarwin-kernel/README.md:90`);
  `tarwin-net/check-kernel-profile.sh:14` still names 45 of the
  module's 76 files. Outside `tarwin-net`, its tests, the fuzz target
  and the `BlockQTest` tool, the module is imported by
  `tarwin-device/restart-paths` and `tarwin-trace/observe` only.
  - §21.1 "TCP (RFC 9293 with SACK, timestamps, window scaling,
    RACK-TLP, accurate ECN and L4S; BBRv3 by default, CUBIC
    selectable; Multipath TCP v1)". **Gap, new:** nothing selects a
    control law. `TcpControlLaw` (`TcpConnection.swift:159`) is a
    parameter of the worker's `listen` with the default `.bbr`
    (`NetWorker.swift:1420`); the worker's connect builds its
    connection without one, no endpoint call passes one, and the
    `EndpointOption` list of LibTessera section 15
    (`16-libtessera.md:1556`–`1562`) has no such option. Every
    connection made through the calls is therefore BBRv3, and CUBIC is
    selectable by a test alone. Accurate ECN is negotiated only when
    the law is `.prague` (`TcpConnection.swift:563`, `:602`;
    `TcpListener.swift:540`), so a kernel reached through the calls
    negotiates neither accurate ECN nor L4S. Open question 38.
  - §21.1 "UDP with segmentation and receive offload in both
    directions". Receive: a coalesced frame is expanded when the
    driver's completion reports it (`NetWorker.swift:3172`–`3179`).
    Send: the caller cannot ask for segmentation (no call or option
    carries a segment size). **Gap, new:** what the stack does instead
    is segment a datagram the caller never asked to have segmented. A
    datagram larger than the route's MTU is sent, on an interface
    without the offload, as several UDP datagrams of at most the MTU
    each (`NetPump.swift:1721`–`1736`, `udpSegmentedOutput`,
    `LegacyArrayForms.swift:650`), and with the offload as one frame
    the hardware splits the same way (`sendDatagramMerged`,
    `NetPump.swift:1750`). The test
    `testOversizedDatagramSoftwareSplitsWithoutOffload`
    (`tests/TarwinNetTests/NetWorker.swift:1364`) states it: 3,000
    bytes leave as three packets, "each an independently valid wire
    packet", so the peer receives three datagrams where one was sent.
    Nothing on the send side fragments (the only fragment code is
    `IpReassembly`), and no error tells the caller. The section does
    not say what a send larger than the path allows does; "implements
    IPv6 and IPv4" and UDP leave two answers, fragment (IPv4, and IPv6
    at the source) or refuse, and this is neither.
  - §21.1 last sentence, "DHCPv4 and DHCPv6 clients, DNS, TLS, QUIC and
    VPN protocols run in user space": holds. No source of `tarwin-net`
    names any of them; the one mention is the comment of
    `NetInterface.swift:43`, addresses "from the network service".
    That no such user-space program exists is a gap of Ember and
    LibTessera, not of this section.
  - §21.2 "`Endpoint` objects (LibTessera.md section 15) are the
    kernel's sockets." `EndpointSyncCalls`
    (`EndpointCalls.swift:116`) now answers all fourteen endpoint
    calls and the hosted kernel routes them
    (`TarwindKernel/Calls.swift:557`, `:603`; `CallContext` conforms
    at `EndpointRegistration.swift:9`). **Gaps that stand:** the
    hosted context takes the defaults `callerApplication() -> 0` and
    `callerIsBackground() -> false` (`EndpointCalls.swift:83`, `:86`),
    so every endpoint belongs to application 0 and none is ever
    background (§21.3 rule 2 and §21.5 have nothing to act on).
  - §21.2 "Operations are submitted through port rings." **Gap that
    stands.** The ring's backend for "file, network, stream, GPU,
    fence and service-backed calls" is
    `PortRingAsyncCallBackend.submitCall`
    (`tarwin-ipc/Sources/TarwinIPCObservers/RingExecution.swift:76`–`81`);
    nothing in `tarwin-net`, the hosted kernel or the linked kernel
    conforms to it for endpoints. An endpoint operation is a system
    call that later posts a packet to a port handle
    (`EndpointRegistration.swift`, `postCompletion`). The change of
    5905 (IP-076) carries `Channel.write` and `Channel.read` through
    the ring in the linked kernel and no endpoint operation.
    (Narrowed by NET-060: `EndpointRingCalls` in
    `tarwin-net/Sources/TarwinNet/EndpointRing.swift` conforms to it
    for the eight asynchronous endpoint operations, with
    `tests/TarwinNetTests/EndpointRing.swift` driving transfers,
    refusals, cancellation and port close through a real
    `CompletionPort`. What stands: no kernel composition supplies
    `EndpointRingContext`, hands the backend to its ring work or gives
    it the port's parked work of kind 7, and `TarwinNet` is not in the
    kernel profile.)
  - §21.2 "Sends of large buffers pin pages and transmit without
    copying". **Gap that stands, narrower:** the mechanism is there
    (NET-013, NET-029) and runs in tests. In the one composition, the
    context does not implement `pinTransmit`, and the defaults
    `canPinContiguousTransmit` and `canPinTransmit` are false
    (`EndpointZeroCopy.swift:70`, `:76`): every send of the hosted
    kernel copies.
  - §21.2 "receives may use buffers registered in advance, which the
    network stack fills directly". **Gap that stands**, in the
    package's own words: "the registration model does not exist as
    such" (`tarwin-net/AUDIT.md:208`–`213`). A receive fills the
    buffers of the operation that was posted; no call registers
    buffers ahead of operations, and LibTessera section 15 defines
    none.
  - §21.3 rule 1. The four entitlement bits match
    `tarwin-security/Sources/TarwinSecurity/CodeImage.swift:73`–`81`.
    `NetWorker.networkLocal` exists (`NetWorker.swift:1323`) and
    `create` still writes the literal `(1 << 3)`
    (`EndpointCalls.swift:204`). An endpoint whose process holds only
    the local entitlement may bind 169.254/16, 224/4, fe80::/10 and
    ff00::/8 (`isLocalOnlyTuple`, `NetWorker.swift:1257`–`1265`),
    which is the rule's "link-local and multicast discovery"; it may
    not bind loopback. `16-libtessera.md:1528` says the reverse of the
    same entitlement, "(loopback only)". Open question 37. **Gap that
    stands:** the hosted context maps client, server and local only
    (`EndpointRegistration.swift:16`–`21`), so no process there holds
    raw or VPN.
  - §21.3 rule 2 "The network service, holding the `Network` resource,
    installs per-application policy". **Gap that stands.**
    `setApplicationInterfaceAccess` (`ApplicationPolicy.swift:24`) and
    `NetworkAuthority` (`:7`) have no caller outside the package's
    tests, no system call reaches them, and LibTessera section 15
    defines no call for them. "Filters run as packet-filter probes
    (section 27)": filters are attached only by
    `tarwin-trace/observe/Sources/TarwinObserveNet/NetworkFilters.swift:64`,
    `:111` and `:142`, a module that only the conformance registry
    names (`conformance/Sources/HostSuites/Registry.swift:608`). Open
    question 38.
  - §21.3 rule 3 "VPN applications with `tessera.network.vpn` receive
    tunnel endpoints". **Gap that stands.** `activateTunnelEndpoint`,
    `configureTunnel`, `clearTunnelRoutes`, `drainTunnel` and
    `injectTunnel` (`NetWorker.swift:660`–`710`) have no caller outside
    the package and its tests; `Endpoint.create` accepts protocols 0
    to 3 (`16-libtessera.md:1533`), none of them a tunnel, and no call
    carries "the traffic the VPN configuration selects". There is no
    "tunnel ring": the two functions that move packets are calls on
    the worker. Open question 38.
  - §21.4. No program registers an interface from a driver: no source
    outside `tarwin-net`, its hosted package, its benchmarks and tests
    constructs a `NetRxDriver` or a `NetTxBridge`, and
    `drivers/virtio/Sources/VirtioNetService` imports `TarwinNetWire`
    alone. The finding FZ-021 stands: `VirtioGuest/Net.swift:137`–`140`
    writes the checksum start at bytes 8 and 9 of the transmit header
    (`conformance/fuzz/README.md:77`,
    `transmit-header-differs-from-layout`, still open).
  - §21.5. `EndpointIoCalls.swift:105` still refuses send flag bit 2
    (`flags & ~3 == 0`) where `EndpointSyncCalls` accepts it
    (`flags & ~7`), and `EndpointIoContext` has no conformer outside
    tests.
  - §21.6. No target of the table is measured on a reference machine
    (`tarwin-net/AUDIT.md`: "remains unmeasured on reference
    hardware").
- Folded at 6370 (NET-057, the change of 6213; read, `MessageRing`
  tests run: 10 passed), §21.1 and §21.5. The datagram receive path has
  fixed forms: `MessageRing`
  (`tarwin-net/Sources/TarwinNet/MessageRing.swift:57`),
  `DirectReceiveList` (`:268`), `admitMessage` (`:481`),
  `DatagramGroups` (`Receive.swift:37`), `ReceivePosts` (`:121`) and
  `DatagramBinding` (`:210`). `tarwin-net/check-kernel-profile.sh` now
  names 47 of the module's 77 files (it added `Receive` and
  `MessageRing`), which supersedes the "45 of the module's 76 files"
  of the entry above. **Gap that stands:** `UdpEndpoint`,
  `DatagramPeer` and `MessageQueue` are still the growing forms of
  `LegacyArrayForms.swift` and `UdpMailbox.swift`, 30 files of the
  module are outside the kernel-profile check, and
  `tessera/build/tarwin-kernel/README.md:88`–`:90` still names
  `TarwinNet` as the one module excluded from the linked kernel for
  failing that compile; nothing of this section runs in a kernel.
- Folded at 6511 (NET-058, the change of 6400; read, tests not run),
  §21.1 and §21.5. The datagram send path has fixed forms:
  `DatagramEgressRing`
  (`tarwin-net/Sources/TarwinNet/DatagramEgress.swift:90`; `reserve`
  `:190`, `write` `:223`, `commit` `:240`), `HeldPacket` (`:29`) and
  `DatagramCork` (`:377`). `tarwin-net/check-kernel-profile.sh:14` now
  names 48 of the module's 77 files (it added `DatagramEgress`), which
  supersedes the "47 of the module's 77 files" of the entry above.
  **Gap that stands:** `DatagramSend.swift`, `UdpMailbox.swift` and
  `LegacyArrayForms.swift` are not in that list, and the mailbox
  classes that own and grow the rings' storage are not converted
  (`tarwin-net/AUDIT.md:405`–`:412`); 29 files of the module are
  outside the kernel-profile check, and
  `tessera/build/tarwin-kernel/README.md:88`–`:90` still names
  `TarwinNet` as the one module excluded from the linked kernel;
  nothing of this section runs in a kernel.

- Folded at 7266 (NET-061 and NET-062, the changes of 7073 and 7146;
  read, `TunnelRouteTableTests`, `TunnelRingTests` and
  `TcpOutputRingTests` run here: 19 tests passed), §21.3 rule 3 ("the kernel routes the traffic
  the VPN configuration selects into the application's tunnel ring
  and accepts its decapsulated packets") and §21.1 with §8.1.
  - The VPN mechanism has fixed forms in `Tunnel.swift`.
    `TunnelRouteTable`
    (`tarwin-net/Sources/TarwinNet/Tunnel.swift:71`): the selected
    prefixes in words the owner supplies, found through a keyed index
    and a count per prefix length, never by a scan; `replace` (`:254`)
    exchanges one tunnel's set whole or not at all; `tunnel(for:)`
    `:379`, `tunnel(forPacket:)` `:419`. `TunnelRing` (`:626`): the
    selected packets held for the application in a byte ring, with a
    packet and byte budget shared with what the application injected
    (`enqueue` `:744`, `reserveInjection` `:811`, `cancelInjection`
    `:829`). This supersedes one sentence of the §21.3 rule 3 gap
    above, "There is no 'tunnel ring'": the ring's storage form now
    exists.
  - A stream's untransmitted payload is `TcpOutputRing`
    (`tarwin-net/Sources/TarwinNet/TcpOutput.swift:30`): owned bytes
    and ranges of pinned sources (§21.2) in storage the owner
    supplies; `append` `:166` and `:183`, `headBytes` `:155`, and
    `adopt` (`:296`), which replaces one source's ranges with owned
    copies in place or leaves the queue as it was.
  - `tarwin-net/check-kernel-profile.sh:14` now names 50 of the
    module's 79 files (it added `Tunnel` and `TcpOutput`), which
    supersedes the "48 of the module's 77 files" of the entry above.
    Tests: `tests/TarwinNetTests/TunnelRouteTable.swift` (7),
    `TunnelRing.swift` (7) and `TcpOutputRing.swift` (5), each
    with a model comparison and a cost test at growing sizes.
  - **Gaps that stand.** The users of the three forms are unconverted
    and reach them through owners that allocate:
    `NetworkTunnelTable`, `NetworkTunnel` and `TcpOutputQueue`
    (`LegacyArrayForms.swift:3200`, `:3278`, `:3416`), held by the
    worker's dictionary of tunnels (`NetWorker.swift:143`, `:144`)
    and by the connection (`TcpConnection.swift:286`). 29 files of
    the module are outside the kernel-profile check
    (`tarwin-net/AUDIT.md`, "Not converted"), and
    `tessera/build/tarwin-kernel/README.md:90` still names `TarwinNet`
    as the one module excluded from the linked kernel. The rest of
    the §21.3 rule 3 gap is unchanged: `activateTunnelEndpoint`,
    `configureTunnel`, `clearTunnelRoutes`, `drainTunnel` and
    `injectTunnel` (`NetWorker.swift:671` to `:733`) have no caller
    outside the package and its tests, `Endpoint.create` names no
    tunnel protocol, and `TunnelRing` is the worker's queue, mapped
    into no process: an application has no ring to read (open
    question 38). Nothing of this section runs in a kernel.

- Folded at 7724 (NET-063, the change of 7561;
  `TcpFlightRingTests` run here, 4 passed), §21.2 and the kernel
  profile of this section: a stream's transmitted, unacknowledged
  segments are `TcpFlightRing`
  (`tarwin-net/Sources/TarwinNet/TcpFlights.swift:71`), over storage
  the owner supplies: `append` `:308`, `trimFirst` `:387`,
  `index(ofSequence:)` `:477`, `acknowledgeSelectively` `:489`,
  `markLost` `:515`, `firstLost` `:545`, `adopt` `:565`. The cost
  test `testAcknowledgmentCostDoesNotGrowWithFlights` compares 64
  with 32,768 flights.
  - `tarwin-net/check-kernel-profile.sh:14` now names 51 of the
    module's 80 files (it added `TcpFlights`), which supersedes "50
    of the module's 79 files" above; 29 files are still outside the
    check.
  - **Standing:** the connection does not use the ring.
    `TcpConnection` still holds `flights = TcpFlightQueue()`
    (`TcpConnection.swift:236`), the allocating form
    (`LegacyArrayForms.swift:3535`), so the retransmission queue of a
    running stream is unchanged, and `TarwinNet` is still not in the
    linked kernel. It changes no status.

- Folded at 7912 (NET-064, the change of 7890; read, tests run), §21.1
  ("The kernel implements ... TCP") under the kernel profile of §8. A
  connection's two ends and the writer of its segments are `TcpPath`
  (`tarwin-net/Sources/TarwinNet/TcpPath.swift`): `writeSegment`
  writes the IP header, the TCP header, the padded options, the
  payload and the checksum at the cursor of a `PacketWriter` over
  storage its caller supplies, and refuses, writing nothing, what
  cannot be sent. It is in the list `check-kernel-profile.sh`
  compiles (`:14`), and `TcpConnection`, `TcpListener`, `NetPump` and
  `TcpService` hold a path instead of two address arrays. The change
  also folds the pseudo-header seed fully, where one fold lost a carry
  (NET-064's own finding).
  - Run here: `TcpPathTests` (12 passed).
  - **Standing:** the array-returning `encode`, `tcpTimestamp` and
    `tcpSynOptions` remain in `LegacyArrayForms.swift` as wrappers
    "until the connection is converted" (NET-064), so a running
    connection still allocates for every segment, and `TarwinNet` is
    still not in the linked kernel. It changes no status.

- Folded at 8240 (NET-065, the change of 8156; read, tests run), §21.1
  ("The kernel implements ... TCP", with it MPTCP subflows) under the
  kernel profile of §8 and the performance rule that a segment may not
  cost more as unacknowledged data grows. The mappings a subflow has
  bound and its peer has not acknowledged are `MpMappingRing`
  (`tarwin-net/Sources/TarwinNet/MpMappings.swift:45`): two-word
  records in words the owner supplies (`init(formatting:mappings:)`
  `:66`), in order of subflow sequence number. `append` (`:146`)
  refuses a mapping that starts before the end of the last one, is
  longer than the length limit or does not fit;
  `mapping(startingAt:)` (`:166`) and `continuesMapping(at:)` (`:187`)
  find by bisection; `removeAcknowledged(through:each:)` (`:214`)
  drops from the head. The file is in the list
  `check-kernel-profile.sh` compiles (`:14`).
  - Run here: `MpMappingRingTests` (11 passed, among them agreement
    with an array model across sequence wrap and the two cost tests:
    lookup, and binding with acknowledging, do not grow with the
    number of mappings). `check-kernel-profile.sh` was not run.
  - **Standing:** the connection holds the ring through
    `MpMappingQueue` (`TcpConnection.swift:334`), the growing form of
    `LegacyArrayForms.swift:3763`, which allocates its words and
    reallocates to grow (`:3788`), "until the connection is
    converted" (NET-065). A running subflow therefore no longer reads
    or rebuilds the whole table for a segment, and still allocates
    when its mappings outgrow the ring. `TarwinNet` is still not in
    the linked kernel. It changes no status.

### §22 GPU and accelerator support — Partial

- §22.1: `tarwin-gpu/Sources/TarwinGPU/Memory.swift:40`. §22.2:
  `FenceObject.swift:12`. §22.3: `Doorbell.swift:2`,
  `tarwin-device/Sources/TarwinDevice/DoorbellCall.swift`.
- §22.4: fence waits carry the waiter's priority into a per-timeline heap
  and donate the maximum to the driver's completion threads
  (`Timeline.swift`, `FenceObject.swift`); presentation deadlines become
  work-interval deadlines (`Presentation.swift`). Ember.md contract pieces
  the kernel side owns: output protection (`OutputProtection.swift`),
  program admission (`Program.swift`), recovery and epochs
  (`Recovery.swift`), counter access, capture and debugging rules
  (`Observability.swift`, GP-042), shared virtual addressing admission
  and retirement order (`SharedVirtual.swift`, GP-043).
- §22.1 with §13.9 and Appendix A.2: `AddressReservation.swift` (GP-048)
  draws where a process GPU address space sits, one of 2^24 positions in
  `2^46` to `2^47 − 2^36`, and keeps one process's reservations apart;
  `AddressReservationScaleBenchmark.swift` holds reserve and release flat
  beside 16,384 reservations. Host tests, and `gpu.address-spaces` on the
  three QEMU machines with fixed words in place of a generator.
- §22.2 system calls: `tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift`
  (GP-047). `FenceCalls` decodes `Fence.wait` and `Fence.signal` in register
  form; `KernelFences` holds the fences in pinned storage and
  `KernelFenceContext` blocks the calling thread until its value is
  signalled, its wait cancelled or the driver's slot revoked. Host tests
  (`tests/TarwinGPUTests/FenceCalls.swift`) run it with sleeping threads
  and the real handle table; `FenceCallsScaleBenchmark.swift` holds the
  call, lifetime and revocation costs flat beside 4,096 fences.
- Narrowed by GP-049: `tarwin-gpu/gpu-kernel` (`TarwinGPUKernel`) joins
  the fence pool to the native call context and the device slots.
  `KernelFenceSpace` (`Sources/TarwinGPUKernel/KernelFenceSpace.swift`)
  conforms `FenceMachine` to the kernel's `CallMachine` (waits sleep in
  the object space's address wait table, lookups run in its read epoch),
  ties a slot's fences to its lease and revokes them by group;
  `KernelGpuFenceContext.createFence`
  (`Sources/TarwinGPUKernel/KernelFenceContext.swift`) makes a fence for
  the holder of a `DeviceSlot` over a pinned word of a Memory object.
  Verified by `gpu-kernel/Tests/TarwinGPUKernelTests/FenceSpaceTests.swift`
  (sleeping threads over the real task, handle, device and wait tables;
  `Cancelled` on a stop, `DeviceLost` on slot close and surprise removal,
  donation, reclamation) and `FenceSpaceBenchmarkTests.swift` (flat beside
  4,000 fences on 4,000 slots); `gpu-kernel/check-embedded.sh` compiles it
  without allocation for the three targets.
- Narrowed by GP-053: `tarwin-gpu/gpu-donation` (`TarwinGPUDonation`,
  `Sources/TarwinGPUDonation/FenceDonation.swift`) is the section 22.4
  half of `FenceCallMachine`: `FenceDonation.donate` and `addWorker`
  answer `donate(fence:group:priority:)` and
  `completionThread(group:register:)`, and the floor a group's fences
  lend reaches the scheduler through the wait-donation graph
  (`lending(_:)`), so it also crosses a lock a completion thread waits
  for. `KernelGpuFenceContext.setCompletionThread` is the driver's entry.
  Verified by `gpu-donation/Tests/TarwinGPUDonationTests` over
  `SchedulerHeart` and the real `WaitDonation` (a randomized run against a
  reference model; flat beside 16,384 devices),
  `gpu-kernel/Tests/TarwinGPUKernelTests/FenceSpaceTests.swift` (the group
  a donation names, registration and its refusals) and
  `gpu-donation/check-embedded.sh`.
- Narrowed by GP-055: `tarwin-gpu/gpu-memory` (`TarwinGPUMemory`,
  `Sources/TarwinGPUMemory/FenceWordPins.swift`) is the memory half of
  `FenceCallMachine`: `FenceWordPins.pin` answers `pinFenceWord` over a
  `MemoryComposition` of `tarwin-mm` (the page made resident, the
  object's own and pinned; the word's kernel address inside frame
  memory) and `release` answers `unpinFenceWord` from any context, the
  unpinning itself done by the memory worker's `drain`. Verified by
  `gpu-memory/Tests/TarwinGPUMemoryTests/FenceWordPinTests.swift` over
  the real `MemoryObjectSpace` and `MemoryComposition` (the kernel's word
  is the word the object reads; decommit and destruction refused while
  pinned; a retired object destroyed after the drain; a clone's frame not
  written; refusals leave nothing pinned; releases from eight threads
  each drained once), `FenceWordPinBenchmarkTests.swift` (flat beside
  8,192 pins) and `gpu-memory/check-embedded.sh`.
- Gap: no kernel image registers `FenceCalls` over `KernelGpuFenceContext`
  in its dispatcher yet, and none implements `FenceCallMachine`: nothing
  composes `FenceDonation` with a kernel's scheduler or `FenceWordPins`
  with its memory worker. `createFence` and `setCompletionThread` have no call number
  (the private call bank has no such calls), so nothing in user mode
  reaches them.
  `GpuRecoveryEvidence` (`Recovery.swift`) is implemented only by host
  tests.
- Evidence on a target: `conformance/check-gpu-guest.sh` boots the
  conformance guest on the aarch64, x64 and rv64 QEMU machines and runs
  memory charging, the device-local aperture, fences (waiters on other
  processors, donation, cancellation, removal), GPU address spaces, the
  user-mode queue pair across two processors with a corrupted producer
  position, presentation deadlines, and Ember presenting through the
  paravirtual GPU with the device model and compositor path on a second
  processor. Emulator evidence only. `gpu.fences` also makes the two
  system calls through `FenceCalls` with the callers blocked on other
  processors: success at the value and not before, Cancelled, DeviceLost
  on slot revocation, donation, and destruction with the last handle. The
  waiters there are processors parked in the call, not threads of a
  kernel scheduler.
  `gpu.doorbell-revocation` runs on the aarch64 and rv64 machines
  (`conformance/guest/Sources/GuestCases/GpuDoorbell.swift`, GP-046,
  GP-057): the image hosts a kernel (EL1, VS-mode) and a client (EL0,
  VU-mode) under a second-stage translation (`ArmStageTwo`, Sv48x4
  `GuestRadixTables`) that leaves the doorbell page unbacked, and hands
  each access to `TvGpuDoorbellPage`. The rv64 machine of that plan has the
  hypervisor extension turned on (`conformance/check-gpu-guest.sh`). The
  client's leaf is the one `armUserPageCached` or `rvUserPageCached`
  makes, the grant goes through `DoorbellEnforcement`,
  `grantDoorbell` and `DoorbellMappings`, and the kernel's own exception
  registers show stores completing, loads and fetches faulting, and a
  fault of the client's own translation with nothing reaching the device
  after `DoorbellMappings.revoke`. Gap: no x64 case; the plain q35 machine
  gives the image nothing beneath it to trap the page unless the host's
  processor does.
- §22.3 attributes: `tarwin-gpu/Sources/TarwinGPU/Doorbell.swift`
  (`DoorbellEnforcement`, GP-044). No supported instruction set can make a
  native process's page store-only, so ordinary device memory is refused as
  a doorbell and only a page trapped by a device model that faults loads
  and fetches is granted; the paravirtual GPU's doorbell page is specified
  that way (`drivers/tvgpu/Sources/TvGpuGuest/Doorbell.swift`, GP-045).
  Gap: outside the conformance guest's aarch64 and rv64 case no architecture port or
  VM hook consults the decision yet, and tvmm does not yet expose the
  paravirtual doorbell page to a guest.
- §22.3 over the native call context (GP-052):
  `tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDoorbellContext.swift`
  (`KernelGpuDoorbellContext`, the context of `DoorbellGrantCall` for
  `MmioRange.grantDoorbell`) and `KernelDoorbellSpace.swift` (the grant
  records). "Only pages the driver designates": the page must be one
  `DoorbellCallMachine.doorbellBacking` reports, else AccessDenied. "The
  range is one page": a whole register page inside the range's aperture,
  else InvalidArgument. "Records the grant so it is revoked with the
  driver's slot": `revoke(group:)`, called from `GroupTeardown.revokeMaps`,
  unmaps every grant of the group and holds the teardown until each is
  unmapped. Verified by
  `gpu-kernel/Tests/TarwinGPUKernelTests/DoorbellSpaceTests.swift` over the
  real task, handle and device tables (slot close, surprise removal, an
  unmapping that is not finished, a second lease, a handle in another
  process, client withdrawal) and `DoorbellSpaceBenchmarkTests.swift` (flat
  beside 4,000 grants on 4,000 slots); `check-embedded.sh` compiles it
  without allocation for the three targets. Gap: no kernel image registers
  the provider or implements `DoorbellCallMachine`; the mapping and
  unmapping of the page and the designation exist only in the host tests'
  machine.

- Re-read clause by clause at 2707. Who calls what: outside its own
  tests, `TarwinGPU` is imported by the conformance guest
  (`conformance/guest/Sources/GuestCases/Gpu.swift`, `GpuDoorbell.swift`)
  and by the hosted drivers (`drivers/metal-gpu`, `drivers/mac-display`).
  It is in the module list of the kernel image
  (`tessera/build/tarwin-kernel/build-kernel.sh:123`), but no source of
  `TarwinKernel` names a type of it, so `GpuFootprint`,
  `DeviceMemoryTable`, `GpuAddressReservations`, `PresentationQueue` and
  `KernelFences` run only in the guest cases and host tests.
- §22.1 rule 1 ("which the driver maps into client processes (for
  CPU access through resizable BARs) on Ember's request"): implemented
  for the native call context by `KernelDeviceMemorySpace` and
  `KernelGpuMemoryContext`
  (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDeviceMemorySpace.swift`,
  `KernelDeviceMemoryContext.swift`; GP-054): a driver describes whole
  pages of a memory aperture of its slot for a client, the bytes are
  charged to that client (rule 2) through
  `DeviceMemoryCallMachine.chargeDeviceMemory`, and the memory is mapped
  into client processes and unmapped with the slot (§19.6 step 1) or the
  client. Tests: `DeviceMemorySpaceTests`,
  `DeviceMemorySpaceBenchmarkTests`. Gap: the operations have no call
  number (open question 17), and no kernel image implements
  `DeviceMemoryCallMachine`, so the footprint (§13.13) and the client
  address space are reached only in host tests. The portable
  `DeviceMemoryTable.mapCpu`
  (`tarwin-gpu/Sources/TarwinGPU/DeviceMemory.swift:242`) still hands
  its mapping to a platform callback the guest cases supply.
  §19.3 had forbidden the sharing that this rule requires; corrected
  (TW-036).
- §22.1 rule 2 and §22.3 with TW-037 ("DeviceKit passes it without
  `Manage` or `Inspect` ..., and the kernel requires neither"): closed by
  GP-050. `GpuFootprint.charge` (`tarwin-gpu/Sources/TarwinGPU/Memory.swift`)
  and `DoorbellMappings.grant`
  (`tarwin-device/Sources/TarwinDevice/DoorbellMappings.swift`) had both
  resolved the client's `Process` handle with `need: TarwinRights.manage`;
  they now ask no right and check that the handle is live and names the
  process. Verified by
  `tarwin-gpu/tests/TarwinGPUTests/Memory.swift`
  (`testOnlyLiveHandleForLedgerOwnerCanChargeAndNeedsNoRight`),
  `tarwin-device/tests/TarwinDeviceTests/DoorbellMappings.swift` and
  `DoorbellCall.swift`, with handles that carry no rights; the guest case
  `gpu.doorbell-revocation` grants with such a handle too.
- §22.2 ("a 64-bit value in memory visible to CPUs and devices"):
  `FenceObject` and `KernelFences.create` take the word's address from
  their caller and store the initial value before a handle exists. In the
  native kernel the word is one of a Memory object, pinned by
  `FenceWordPins` (GP-055), so every mapping of that object, the driver's
  and a client's read-only one, reads what the kernel signals; mapping
  the object into a client and programming its address into the device
  are the driver's ordinary Memory and DMA calls. "Fences can be exported to other processes": a handle derived with
  fewer rights reaches the same timeline
  (`tests/TarwinGPUTests/FenceObject.swift:30`), and the fence handles of
  `tests/TarwinGPUTests/FenceCalls.swift` carry `Transfer`. The trace
  event of §28.2 for a fence signal leaves the pool through
  `FenceMachine.signaled(fence:value:)` and, in the native kernel,
  `FenceCallMachine.fenceSignaled(fence:value:)` (GP-051): once per
  `Fence.signal` that advanced the timeline, with the fence's KOID and the
  value. Verified by `tests/TarwinGPUTests/FenceCalls.swift`,
  `gpu-kernel/Tests/TarwinGPUKernelTests/FenceSpaceTests.swift` and the
  guest case `gpu.fences`. Gap: no kernel image implements
  `FenceCallMachine`, so nothing yet passes the event to
  `KernelObserver.fenceSignal` (see §28).
- §22.4 ("presentation deadlines ... are passed to the driver as
  work-interval deadlines"): `PresentationQueue` (`Presentation.swift`)
  owns a `TarwinSched.WorkInterval` and sets each frame's deadline on it;
  it is built by the guest case `gpu.presentation-deadline` and the tests
  only.

- Re-read clause by clause, caller by caller, at 6045 (read;
  `DoorbellSpaceTests`, `FenceSpaceTests` and `DeviceMemorySpaceTests`
  of `tarwin-gpu/gpu-kernel` run here, 48 tests passed; the guest cases
  were not rerun). Status stays Partial. No change to `tarwin-gpu` has
  landed since GP-054 (5740), so what follows is about who calls it.
  - Who calls what now. `TarwinGPU` is imported, outside its own
    packages and tests, by the conformance guest
    (`conformance/guest/Sources/GuestCases/Gpu.swift`,
    `GpuDoorbell.swift`), the hosted drivers (`drivers/metal-gpu`,
    `drivers/mac-display`), the macOS host application
    (`apps/tessera-mac/Sources/TesseraHostKit/PreviewGPU.swift`, for the
    presentation result only) and the trace sites
    (`tarwin-trace/observe/Sources/TarwinObserveSites/KernelPathSites.swift:1`).
    `TarwinGPUKernel` and `TarwinGPUDonation` are imported by nothing
    but their own tests. The linked kernel still lists
    `tarwin-gpu/Sources/TarwinGPU` among its modules
    (`tessera/build/tarwin-kernel/build-kernel.sh:152`; `gpu-kernel`
    and `gpu-donation` are not listed) and no source of `TarwinKernel`
    names a fence, a doorbell or a GPU type; the hosted kernel
    (`tessera/build/tarwin-hosted`) has none either. So the 2707
    finding stands for both kernels: every rule of this section runs in
    the guest cases and host tests only.
  - The three calls of this section (`Fence.signal` 65802, `Fence.wait`
    65803, `MmioRange.grantDoorbell` 65805,
    `tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:172`, `:173`,
    `:175`) have their user side in LibTessera
    (`libtessera/Sources/LibTesseraNative/DeviceKit.swift:216`, `:245`,
    `:252`), tested against `FenceCalls` and `DoorbellGrantCall` over
    contexts the tests supply
    (`libtessera/Tests/LibTesseraNativeTests/DeviceKernelTests.swift:211`,
    `:253`). **Gap:** none of the three is among the 35 calls the
    on-target System calls suite serves
    (`conformance/syscall-boundary.tsv` has no row for them; section
    34's entry of AC-041), and `gpu.fences` enters `FenceCalls` from
    the guest image, not through a trap from user mode.
  - §22.1 rule 1 ("allocate system memory for GPUs as Memory objects
    and map them into devices through `DmaBuffer`s"):
    `GpuAllocation.validateSystemBinding`
    (`tarwin-gpu/Sources/TarwinGPU/Memory.swift:152`) checks one
    Memory, DmaBuffer and IommuDomain composition against
    `GpuSystemMemoryMappingFacts` (`:17`), which its comment says are
    "read from a live DMA mapping by the device registry". **Gap:** no
    source of `tarwin-device` builds those facts; the only
    constructions are the guest case
    (`conformance/guest/Sources/GuestCases/Gpu.swift:162`) and the
    tests, from values they choose, so nothing ties a GPU allocation to
    a `DmaBuffer` the kernel's `DmaBuffer.create` made.
  - §22.1 rule 2 ("charged to that process's footprint (section
    13.13)"): `GpuFootprint.charge` (`Memory.swift:190`) adds the bytes
    to the job tree's record of the process
    (`tarwin-object/Sources/TarwinObject/JobTree.swift:667`,
    `resizeFootprint`), which is where a job's memory limit is
    enforced, and takes the process's other memory as an argument
    (`nonGpu`). **Gap:** `GpuFootprint` is constructed by the guest
    cases and tests only; no other source calls `resizeFootprint`; and
    the one function that sums a GPU term into a process's footprint,
    `processFootprint(... gpuBytes:)`
    (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1563`), has no
    caller (section 13's entry on §13.13). The hosted kernel's
    footprint (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryFootprint.swift`)
    has no GPU term. So no reader of a footprint (`ProcessInfo`, the
    pressure policy of §13.10) sees GPU memory in any kernel.
  - §22.1 rule 3 ("for shared virtual addressing they use the
    process's page tables (section 13.12)"): the admission and the
    retirement order exist (`SharedVirtual.swift`, `AddressSpace.swift`,
    GP-043), and `GpuSharedVirtualSpace`
    (`tarwin-gpu/gpu-memory/Sources/TarwinGPUMemory/SharedVirtualSpace.swift`,
    GP-056) joins them to a PASID of `tarwin-device`'s `SvaDomain` and
    to `tarwin-mm`'s `SharedVirtualAddressingTable`: it binds the
    process's page tables, admits a range from the mapping the
    process's `UserAddressSpace` holds at the address (not from stated
    facts), turns device page requests into the memory manager's, and
    runs one retirement over both orders. Tested over the real domain,
    address space, object space and binding table
    (`gpu-memory/Tests/TarwinGPUMemoryTests/SharedVirtualSpaceTests.swift`),
    with a scale benchmark, and compiled without allocation for the
    three targets (`gpu-memory/check-embedded.sh`). **Gap:** no kernel
    image constructs a `GpuSharedVirtualSpace`; no architecture port
    implements `GpuSharedVirtualHardware` (the IOMMU's attach and the
    six retirement steps); no call binds a PASID (open question 29);
    there is no on-target case.
  - §22.2 ("Ember's shared events are fences"): Ember's client-side
    shared event is a value of its own
    (`ember/Sources/Ember/SharedEvent.swift:17`; its comment has the
    exported event be "a Tarwin fence that the driver's completion
    handling signals"). No source under `ember/Sources` imports
    `TarwinGPU` or makes a `Fence`; the paravirtual presentation that
    signals a fence is a test (`ember/Tests/EmberTests/ParavirtualPresentation.swift`).
    This follows from open question 17: no call creates a fence.
    The trace sites now turn a signal's reply into the event of §28.2
    (`KernelPathSites.swift:59`: only a reply that advanced the
    timeline is recorded); its callers are its tests, so the 2707 gap
    (nothing passes a signal to `KernelObserver.fenceSignal`) stands.
  - §22.3: `MmioRange.grantDoorbell` has two native contexts, as
    section 19's entry of DV-101 records: `KernelGpuDoorbellContext`
    (GP-052, above) and `KernelDeviceContext`
    (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceDoorbells.swift:12`,
    with `DeviceDoorbellHardware`, `DeviceDoorbells.swift:7`). They
    differ in how they answer this section: the first asks the machine
    what stands behind the page (`doorbellBacking`) and decides
    write-only itself with `DoorbellEnforcement.decide`
    (`tarwin-gpu/gpu-kernel/Sources/TarwinGPUKernel/KernelDoorbellContext.swift:95`;
    the decision is `tarwin-gpu/Sources/TarwinGPU/Doorbell.swift:87`);
    the second asks `designates` and leaves the attributes to the
    hardware's `install`, which by its contract refuses where it cannot
    enforce them, so there the decision of GP-044 is each
    composition's to make again. No composition registers either
    context; `DoorbellCallMachine` is conformed to by the tests' machine
    alone, `DeviceDoorbellHardware` by `NoDeviceDoorbells` and the test
    board.
    **Specification corrected (TW-048):** §22.3 required a write-only
    mapping and did not say what a kernel does where no translation is
    store-only, which GP-044 found is every native process on the three
    architectures; it now has the kernel refuse the grant there, as
    Ember.md §29.4 already did, and names never-executable.
  - §22.4: unchanged. `FenceDonation` (GP-053) and `PresentationQueue`
    are composed with a scheduler by tests and the guest cases only;
    the waiters of `gpu.fences` are processors parked in the call.

### §23 The hypervisor — Partial

- §23.1: creation is refused without the entitlement or the resource
  (`tarwin-hv/Sources/TarwinHV/Guest.swift:78`, `admitGuest`); the
  entitlement is read from the signed set at
  `tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift:349`.
- §23.3 `dirtyLog`: bitmap `DirtyLog.swift`, ring `DirtyRing.swift`.
- §23.6, read at 2456 ("on hardware with FEAT_NV2, VMCS shadowing or
  nested SVM, or the RISC-V nested H facilities, `configuration.nested`
  exposes virtualization to the guest; elsewhere it is unavailable";
  "Arm CCA realms, AMD SEV-SNP and Intel TDX, behind
  `configuration.confidential`"): **Gap.** Only the admission exists:
  `admitGuest` refuses `nested` or `confidential` when the host's
  `GuestCapabilities` (`Guest.swift:50`) lacks them, and requires
  attestation and separate support for the combination (HV-002). The
  aarch64 package detects FEAT_NV2 and FEAT_RME
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ProcessorFeatures.swift:131`);
  x64 and rv64 detect neither nested nor confidential support. No source
  in `tarwin-hv` or the architecture packages implements either mode (no
  NV2 guest state, VMCS shadowing, realm, SEV-SNP or TDX), and nothing
  turns detected features into `GuestCapabilities`: its one construction outside
  tests is the conformance guest's limit case, with both false
  (`conformance/guest/Sources/GuestCases/Limits.swift:393`). Both modes
  are optional, so reporting them unavailable conforms; a kernel
  composition has to build the capabilities from the CPU for that to be
  what happens.
- §23.3: calls `tarwin-hv/Sources/TarwinHVCalls/MachineCalls.swift:53`; all
  ten exit kinds `tarwin-hv/Sources/TarwinHV/Guest.swift:150`.
  A vCPU stopped at a wait exit is re-entered only when its controller has
  an interrupt; `run` sleeps meanwhile (`Guest.swift`
  `begin(_:interruptPending:)`, `Native.swift` `runIdleAwareCpu`, HV-023).
  No architecture run path calls it yet: the probes still use `runCpu`.
- §23.4: posted interrupts `X64Interrupts.swift:1`; Intel VMX
  `VMXControls.swift:18`. §23.5: `Assignment.swift:16`.
  Nested page tables for NPT `GuestRadixTables.swift:4`.
  SVM host mode: VMCB layout, admission, control area, ASID pool, exit
  classification, AVIC table entries and exits `SVMHost.swift:1`; TSC offset
  and scaling in both hardware encodings `SVMHost.swift` (`X64TscScaling`).
  The x64 QEMU stage-two probe classifies its real VMMCALL and nested-fault
  exits through `svmExit`.
  §23.4 paravirtual clock and §23.7 guest side (hypervisor detection, clock
  and steal-time readers, kick/yield hints, spin policy), with the
  kernel-handled hypercall and MSR decode for all three architectures
  `Paravirtual.swift:1`.
  The x64 guest entry and exit, for SVM and for VMX, with the §25.8
  guest-to-host mitigations: `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S`
  (`tarwin_x64_svm_run`, `tarwin_x64_vmx_run`; AX-045), executed by
  `tarwin-arch-x64/tests/GuestEntryProbe/run.sh` (SVM on QEMU, VMX through
  KVM on an Intel host). The rv64 guest entry and exit:
  `tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S`
  (`tarwin_rv64_guest_run`; AR-049), executed by
  `tarwin-arch-rv64/tests/GuestEntryProbe/run.sh`.
  §23.4 "local APICs" as the guest sees them: xAPIC page and x2APIC MSRs,
  interrupt-command routing across vCPUs and INIT/startup bring-up,
  `X64ApicRegisters.swift` (`X64LocalApicRegisters`, `X64ApicBus`; HV-024).
  The Intel run path composing these (control-register, CPUID, MSR, port,
  halt, hypercall and stage-two exits, interrupt and NMI injection, the APIC
  timer by preemption timer): `VMXGuestCpu.swift`, `X64GuestCpuid.swift`,
  `X64GuestWalk.swift` (HV-025), proven by replayed exits in
  `tests/TarwinHVTests/VMXGuestCpuTests.swift`.
  To verify: `VMXGuestCpu` on a VMX processor with a real guest; nothing has
  executed it outside host tests.
- **Gaps:** nothing in `tarwin-hv` calls the x64 or rv64 guest-entry routines
  yet (its stage-two probes still carry their own entry stubs); aarch64 has
  no guest-entry routine in its architecture package; GICv4.1 direct injection
  (`GICv4.swift:1`: capability gate, vPE identifiers, VMAPP/VMAPTI/VMOVI/VMOVP
  encodings, vPE residency and doorbell) is not yet driven by a physical ITS
  command queue (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/GICv3ITS.swift:29`
  owns that queue) and QEMU 6.2 models no GICv4, so it has host tests only;
  the paravirtual records are computed and decoded, and the scheduler's
  events now carry the three transitions `StealTimeAccount` takes (decision
  TS-105), but no kernel composition forwards them to it yet;
  §23.8 targets are unmeasured.
- At 2620 (HV-026, VM-043, landed at 2605), §23.2 and §23.3 on x64:
  `VMXGuestCpu` has now run on a VMX processor. `tarwin-hv/tests/VMXMachine`
  is a bare-metal Embedded Swift image that is the whole kernel of one
  QEMU/KVM machine with nested VMX and runs the package's stage-two
  tables, run admission, run path and local APICs unchanged; tvmm boots
  Linux on it with one and four processors
  (`tvmm/tests/TVMMTests/VmxMonitorGate.swift:22`). This settles the "to verify" above
  (`VMXGuestCpu` on a VMX processor with a real guest). It is a test composition, as its
  README says: one host processor, no object layer (handles are small
  integers, a memory object is a range of RAM), the §23.3 calls carried
  through a mailbox rather than the system-call path, and nested
  virtualization only. Not run for this audit (it needs a host whose
  KVM offers nested VMX). At 2604 `TarwinHV` did not compile in the kernel
  profile (`X64ApicBus.swift:52`, `:136`; Overall 1); HV-027, landed at
  2630, states that the APIC bus now allocates nothing and the module
  compiles there. Not rebuilt here since; the composition's README
  still lists it as not compiling
  (`tessera/build/tarwin-kernel/README.md:59`), and no linked kernel
  calls the hypervisor. SVM, aarch64 and rv64 have no such run.
- HV-028, §23.3 `getRegisters`/`setRegisters` on x64: sets 4 (extended
  processor state), 5 (the in-kernel local APIC) and 6 (the XSAVE image)
  complete the context of a stopped vCPU, so that §24.4 snapshots and
  migration have something to carry. Layout and validation
  `tarwin-hv/Sources/TarwinHV/X64ContextState.swift`; APIC capture and
  restore `X64ApicRegisters.swift` (`capture`, `restore`); the Intel run
  path's side `VMXGuestCpu.swift` (`captureExtended`, `loadExtended`);
  call routing `tarwin-hv/Sources/TarwinHVCalls/IntegerCalls.swift`
  (`transferContextState`). Proven by host tests only
  (`tests/TarwinHVCallTests/IntegerCallTests.swift`,
  `tests/TarwinHVTests/VMXGuestCpuTests.swift`). **Gaps:** the VMX machine
  monitor does not carry these sets (its mailbox payload is 64 words), so
  no real processor has had a context restored through this code; no
  kernel composition implements the hook; aarch64 and rv64 have no
  equivalent sets (system registers, GIC/AIA state, vector state), and SVM
  has no run path to capture from.
- Read at 2973, clause by clause, caller by caller. The kernel profile
  first: `tarwin-hv/check-profile.sh` was run here at 2916 (before HV-028
  landed) and passes on
  `aarch64-none-none-elf`, `x86_64-unknown-none-elf` and
  `riscv64-none-none-eabi` (`TarwinHV` and `TarwinHVCalls`, `-O
  -no-allocations`, Embedded Swift), so HV-027's statement holds and
  `tessera/build/tarwin-kernel/README.md:59`, which still lists
  `TarwinHV` as not compiling there, is out of date. The rest of the
  read found the following, each a **Gap** unless said otherwise.
  - §23.3, the calls. `VirtualMachineCalls`
    (`tarwin-hv/Sources/TarwinHVCalls/MachineCalls.swift:113`) and
    `IntegerRegisterCalls` (`IntegerCalls.swift:74`) decode the eleven
    numbered calls (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:151`
    to `:161`) over the protocols `VirtualMachineCallContext`
    (`MachineCalls.swift:29`) and `RegisterCallContext`
    (`IntegerCalls.swift:8`). Nothing in a kernel implements either
    protocol: the implementers are the fuzzer's `MachineRecorder`
    (`conformance/fuzz/Sources/HypervisorFuzz/MachineContext.swift:23`),
    the package's test fixtures and the hosted port test's `HostedContext`
    (`tarwin-hv/tests/TarwinHVPortTests/HostedKernel.swift:174`). Neither
    the linked kernel (`tessera/build/tarwin-kernel`) nor the hosted one
    composes them, so every hypervisor call from a process is refused as
    unknown.
  - §23.1 ("Creating virtual machines requires the entitlement
    `tessera.hypervisor` (VMMs, the Android subsystem, developer tools)
    or the `Hypervisor` resource."):
    the decision `virtualMachineCreationPermitted`
    (`tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift:21`)
    has no caller in any source; `admitGuest` (`Guest.swift:78`) takes the
    answer as booleans that only tests and the conformance guest
    (`conformance/guest/Sources/GuestCases/Limits.swift:424`) supply.
  - §23.1 ("Tarwin runs at EL2 with VHE on aarch64, in VMX root or SVM
    host mode on x64, and in HS-mode on rv64."): on aarch64 the linked
    kernel does enter the VHE host regime and checks the read-back
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:94`
    to `:129`) - conformant for that sentence. On x64 nothing outside
    tests and the `VMXMachine` test image executes VMXON or sets
    `EFER.SVME` and `VM_HSAVE_PA`, which
    `tarwin-arch-x64/Sources/TarwinArchX64/GuestEntry.swift:102` states as
    its caller's duty. On rv64 nothing outside tests writes `hgatp`,
    `hedeleg` or `hideleg` (`tarwin-arch-rv64/Sources/TarwinArchRv64/GuestEntry.swift:33`
    leaves `hgatp` to its caller).
  - §23.2 ("One guest CPU, run by the thread that created it"):
    `VirtualCpuState` refuses another thread (`Guest.swift:176`, `:206`) -
    mechanism. `admitVcpu` (`Guest.swift`) bounds a machine at §32's 512
    virtual CPUs and by nothing else (HV-029): it no longer refuses a
    machine with as many virtual CPUs as the host has processors, a bound
    neither §23 nor §32 states and that refused the processor overcommit
    §23.8's density target presumes. §24.2's "Up to the host's count" is
    tvmm's, not the kernel's.
  - §23.3, the exits ("`Exit` reports one of: MMIO access … and canceled
    run."): `GuestExit` (`Guest.swift:149`) names the ten kinds and the
    exit record carries them (`ExitWire.swift`, twelve words). `.reset`
    is produced by nothing. `.shutdown` is produced on x64 only
    (`SVMHost.swift:454`, `VMXGuestCpu.swift:1006`): `armSystemExit` and
    `rvSystemExit` (`SystemExit.swift:4`, `:28`), which classify PSCI and
    SBI system-reset requests, have no caller outside tests. `.debug` is
    produced on SVM only (`SVMHost.swift:493`). "guest exception the VMM
    asked to see": no call lets a monitor ask (§23.3 lists none, see open
    question 22); VMX writes an empty exception bitmap
    (`VMXGuestCpu.swift:443`), SVM takes one as a parameter that only
    tests set (`SVMHost.swift:182`), aarch64 and rv64 classify no guest
    exception. `svmExit` (`SVMHost.swift:423`), `runIdleAwareCpu`
    (`Native.swift:58`), `changeMapping` (`Native.swift:97`) and
    `admitAssignment` (`Guest.swift:105`) have no caller outside the
    package and its tests.
  - §23.3 ("VirtualMachine.dirtyLog(range) -> bitmap, or a dirty ring"):
    the call returns the bitmap only, at most 64 words a call
    (`MachineCalls.swift:92`, `:222`). The ring of decision HV-011
    (`DirtyRing.swift`) is reached by no call and by no run path.
  - §23.3 ("VirtualCpu.getRegisters(set), setRegisters(set, values)"):
    on x64 the sets are now the complete context of a stopped virtual CPU
    (HV-028, landed at 2933, entry above; `IntegerCalls.swift:127` to
    `:137`). On aarch64 and rv64 they remain integer, program and
    completion (`ProgramState.swift:15`): no floating-point or vector
    state, no EL1 system registers or VS-mode CSRs, no state of the vGIC,
    the AIA files or the virtual timers (§23.4), so a monitor there cannot
    read what §24.4 ("Snapshots of complete machine state to TRFS
    (incremental, using TRFS clones), restore, live migration between
    hosts") has to save. Open question 22.
  - §23.4 ("local APIC with APICv or AVIC posted interrupts", "TSC offset
    and scaling"): the VMX run path writes the TSC offset
    (`VMXGuestCpu.swift:441`) and neither TSC scaling nor APICv or posted
    interrupts; `X64TscScaling` (`SVMHost.swift:262`) is used inside that
    file only. The vGIC with ITS, the AIA guest interrupt file
    (`GuestInterruptFile.swift`), the virtual timers and `GuestClock`
    have no caller outside the package and its tests.
  - §23.5 ("VirtualMachine.assignDevice(slot) // with the Hypervisor
    resource or a DeviceKit grant"): `Assignment.swift:14` orders the
    steps over five closures (reserve the stopped device, install nested
    translation, route posted interrupts, map isolated, enable); nothing
    in `tarwin-device` or an architecture package supplies them.
  - §23.7 ("Tarwin detects hypervisors and uses paravirtual devices
    (virtio and the paravirtual GPU), the paravirtual clock, steal-time
    accounting and paravirtual spin and yield hints."): the guest side is
    `Paravirtual.swift` (`HypervisorPresence` `:462`, `ParavirtualClock`
    `:24`, `StealTimeClock` `:244`, `ParavirtualKick` `:264`,
    `paravirtualSpinStep` `:540`). No source of `tarwin-time`,
    `tarwin-sync`, `tarwin-sched`, an architecture package or the kernel
    composition names any of them: a Tarwin guest reads no paravirtual
    clock, accounts no steal time and gives no spin hint. The code also
    sits in `tarwin-hv`, above the time, lock and scheduler packages that
    would call it, so they cannot depend on it where it is.
    At 5636 (AH-053, the change of 5622; read, tests not run) the hosted
    machine can be a guest:
    `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/GuestPlatform.swift`
    has `installHypervisor` (`:118`), a hypervisor's side that takes a
    CPU away and gives it back at a delivery point (`hypervisorPreempt`
    `:148`, `hypervisorSchedule` `:166`), stolen time per CPU
    (`hypervisorStolenTicks`, `:217`) and a whole-machine pause
    (`pauseGuest`, `:236`), so code that consumes steal time or a kick
    can be tested on the host. It is a model for such tests: no source
    outside `tarwin-arch-hosted` names any of it, and the gap above
    stands (no scheduler, lock, clock or watchdog code of Tarwin
    consumes a paravirtual record on the host or on a target).
  - §33 rule 5 ("The hypervisor API is a LibTessera domain and follows
    LibTessera's versioning."): `tarwin-update/Sources/TarwinUpdate/Versioning.swift:316`
    and `:325` hold the version comparison; `tessera/roadmap/16-libtessera.md`
    has no hypervisor domain. `libtessera/Sources/LibTesseraNative/Hypervisor.swift`
    now has the domain (one typed method per §23.3 operation, typed exits,
    chunked dirty log; LT-025 to LT-028), run against `TarwinHVCalls` in
    `libtessera/Tests/LibTesseraNativeTests/HypervisorKernelTests.swift`.
    **Gap:** tvmm still reaches the calls through its own
    `NativeHypervisor`, not through the domain, and the points of open
    question 22 (guest exceptions, dirty ring, further register sets)
    have no call for the domain to offer.

- §23.4 with §5.1 and §18.2 at 4354 (AH-047, folded at 4400; read,
  tests not run). The hosted virtualization hardware can inject
  directly: a `HostedVirtualizationUnit` made with `hasDirectInjection`
  gives a guest CPU a `HostedGuestInterruptFile`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/DirectInjection.swift:19`,
  `makeInterruptFile` `:224`) of up to 1,023 interrupts, which the guest
  takes after its list registers without an exit; a post to a file that
  is not resident raises its doorbell line; and a message vector can be
  remapped to a file (`routeMessageVector(slot:_:toGuest:interrupt:)`,
  `:258`), so an assigned device's interrupt reaches the guest without
  interrupting a CPU. **Gap that remains:** no source outside
  `tarwin-arch-hosted` and its tests names the file, the doorbell or the
  remapping (searched in every package and `tessera/build`). The posted
  interrupt, AVIC, GICv4.1 and AIA code of `tarwin-hv` and the "route
  posted interrupts" step of `Assignment.swift` are still not run
  against it, and the gaps of §23.4 and §23.5 above stand as written.

- Folded at 5259 (the change of 5206; read, tests not run; it records
  no decision). The hosted machine now models §23.5's translation:
  `assign(device:to:)`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/DeviceAssignment.swift:247`)
  gives a device to a `HostedGuestSpace`, whose stage two then
  translates the device's DMA with the guest's access and feeds the
  dirty log; `bindGuestStage` (`:312`) adds the guest's own tables as a
  first stage walked through stage two; a device is attached to a
  domain or assigned, never both; `invalidateGuestStage` (`:349`,
  `:361`) and `invalidateStageTwo` (`:377`, `:391`) drop cached nested
  translations and `staleAssignedTranslationCount` (`:401`) counts
  those left. **Gap:** nothing of the hypervisor uses it. `assign(device:to:)`,
  `bindGuestStage` and the invalidations are named by no source outside
  `tarwin-arch-hosted` and its `DeviceAssignmentTests`: `tarwin-hv`'s
  hosted port answers the call by appending the slot's name to a list
  (`tests/TarwinHVPortTests/HostedKernel.swift:281`), and the "install
  nested translation" closure of `Assignment.swift` is still supplied
  by nothing, so what the entries above record of §23.5 stands, with
  the model that closure would drive now present.
- Folded at 6370 (AH-055 and AH-056, the change of 6289; read,
  `ConfidentialGuestTests` and `NestedVirtualizationTests` run: 14
  passed), §23.6. The hosted machine now models both optional
  features. Confidential guests: `HostedConfidentialGuest`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ConfidentialGuests.swift:56`)
  with `populate` (`:132`), `reclaim` (`:165`), `makeCPU(entry:)`
  (`:183`), `activate` (`:198`), the unit's `makeConfidentialGuest`
  (`:316`) and `verifyAttestationReport` (`:326`) over a 104-byte
  `HostedAttestationReport` (`:28`). Nested virtualization, on the
  model of FEAT_NV2: `setNestedVirtualization(_:registerPage:)`
  (`Virtualization.swift:707`) redirects the guest's hypervisor
  registers to a page and its guest entry leaves with
  `HostedGuestExit.nestedEntry` (`:366`). **Gap that stands:** no
  source outside `tarwin-arch-hosted` and its tests names
  `makeConfidentialGuest`, `setNestedVirtualization`, `nestedEntry` or
  `HostedConfidentialGuest`. `tarwin-hv` still has only the admission
  of `configuration.nested` and `configuration.confidential`
  (`tarwin-hv/Sources/TarwinHV/Guest.swift:79`–`:102`): it creates no
  realm, shadows no control structure, and has no call by which a
  guest obtains an attestation report (§23.6 rule 2, "with attestation
  reports available to the guest"). The entry above stands, with a
  machine the missing code could be tested on.

- Re-read at 6700, clause by clause, caller by caller (last re-read at
  2973; `vmxRunPathExitBenchmark` run here, see §23.8 below; the other
  tests not run). The searches of the entries above were repeated in
  the sources of every package and of `tessera/build`, outside tests.
  The section's status does not change: the mechanisms are in
  `tarwin-hv`, and no kernel runs a guest.
  - Closed since 2973, a correction of the entries above: the
    composition's README no longer lists `TarwinHV` as not compiling in
    the kernel profile (`tessera/build/tarwin-kernel/README.md:88` to
    `:91` names `TarwinNet` as the one module left), and the kernel
    image build lists `TarwinHV` and `TarwinHVCalls`
    (`tessera/build/tarwin-kernel/build-kernel.sh:144`, `:145`). No
    source of the kernel composition imports either, so the link keeps
    none of it.
  - Closed in part, the first of the **Gaps** above ("nothing in
    `tarwin-hv` calls the x64 or rv64 guest-entry routines yet"): the
    VMX machine monitor enters guests through the architecture
    package's `tarwin_x64_vmx_run`
    (`tarwin-hv/tests/VMXMachine/Monitor.swift:38`, `:149`; its
    `build.sh` assembles `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S`),
    and admits an idle virtual CPU with `begin(_:interruptPending:)`
    (`Monitor.swift:603`; HV-023), so both have run on a VMX processor,
    in a test composition. `tarwin_x64_svm_run` and
    `tarwin_rv64_guest_run` are still named by their own packages and
    probes only, `runIdleAwareCpu` (`Native.swift:58`) still has no
    caller outside tests, and aarch64 still has no guest-entry routine
    (no symbol of `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S`
    enters a guest).
  - §23.3, the calls. **Gap, stands.** The conformers of
    `VirtualMachineCallContext` (`MachineCalls.swift:29`) and
    `RegisterCallContext` (`IntegerCalls.swift:8`) are the fuzzer's
    `MachineRecorder`
    (`conformance/fuzz/Sources/HypervisorFuzz/MachineContext.swift:23`),
    the package's two fixtures, its hosted port test's `HostedContext`
    (`tarwin-hv/tests/TarwinHVPortTests/HostedKernel.swift:173`) and,
    new since 2973, LibTessera's test kernel `HvContext`
    (`libtessera/Tests/LibTesseraNativeTests/HypervisorKernel.swift:213`).
    None is in a kernel: neither `tessera/build/tarwin-kernel` nor
    `tessera/build/tarwin-hosted` names `VirtualMachine` or
    `VirtualCpu`, and the conformance guest's System calls cases
    compose no hypervisor provider, so the eleven calls
    (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:151` to
    `:161`) are refused as unknown by every kernel that boots.
  - §23.3 ("CPU feature set"), new since 2973: on x64 the create
    call's feature word is the set of feature groups `X64GuestFeatures`
    (`tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift:9`; HV-030,
    recorded in section 24), which `X64GuestCpuid` and `VMXGuestCpu`
    honour (`X64GuestCpuid.swift:37`, `VMXGuestCpu.swift:159`). On
    aarch64 and rv64 the word still has no meaning (HV-005 leaves it to
    each architecture and neither has defined it), so a guest there is
    shown whatever the run path of that architecture will pass through,
    and there is no such run path to say what that is.
  - §23.1 ("requires the entitlement `tessera.hypervisor` ... or the
    `Hypervisor` resource"). **Gap, stands:**
    `virtualMachineCreationPermitted`
    (`tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift:21`)
    is still called by nothing; `admitGuest`, `admitVcpu` and
    `GuestCapabilities` are named outside `tarwin-hv` and tests only by
    the conformance guest's limit case
    (`conformance/guest/Sources/GuestCases/Limits.swift:558`, `:563`,
    `:572`), which passes the permission as a constant.
  - §23.1 ("EL2 with VHE", "VMX root or SVM host mode", "HS-mode").
    Stands as written: the linked kernel enters the VHE host regime on
    aarch64 and checks the read-back
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:69`
    to `:85`); on x64 no source outside tests and the VMX machine
    monitor executes VMXON or sets `EFER.SVME`; on rv64 the only
    non-test writes of `hedeleg` and the other hypervisor CSRs are
    those that put back what a suspended hart had
    (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:1878`), and
    nothing writes `hgatp`.
  - §23.3, the exits. Stands: `.reset` is produced by nothing
    (`ExitWire.swift:19` encodes it, `ProgramState.swift:66` accepts
    it); `.shutdown` on x64 only (`SVMHost.swift:454`,
    `VMXGuestCpu.swift:1010`); `armSystemExit` and `rvSystemExit`
    (`SystemExit.swift:4`, `:28`) have no caller outside tests;
    `.debug` on SVM only (`SVMHost.swift:493`); the VMX exception
    bitmap is written as zero (`VMXGuestCpu.swift:447`), so "guest
    exception the VMM asked to see" has no way to be asked (open
    question 22).
  - §23.3 `dirtyLog`, §23.4 and §23.5. Stand: `DirtyRing`,
    `X64TscScaling`, `GuestClock`, the virtual timers of aarch64 and
    rv64 (`ArmVirtualTimer.swift`, `RVVirtualTimer.swift`), the AIA
    guest interrupt file and `Assignment` (`Assignment.swift:5`) are
    named by no source outside `tarwin-hv` and tests; the VMX run path
    writes a TSC offset (`VMXGuestCpu.swift:445`) and no multiplier,
    and neither APICv nor posted interrupts; `tarwin-hv`'s hosted port
    still answers `assignDevice` by recording the slot's name
    (`HostedKernel.swift:280`), with the hosted machine's assignment,
    direct-injection, confidential and nested models (entries of 4354,
    5259 and 6370 above) still named only inside `tarwin-arch-hosted`.
  - §23.7. **Gap, stands:** `HypervisorPresence`, `ParavirtualClock`,
    `StealTimeClock`, `StealTimeAccount`, `ParavirtualKick` and
    `paravirtualSpinStep` (`Paravirtual.swift:462`, `:24`, `:244`,
    `:144`, `:264`, `:540`) are named by no source outside `tarwin-hv`
    and its tests. No kernel that boots under QEMU or tvmm asks whether
    it is a guest.
  - §35 `TARWIN-H0001`, new since 2973: the report of a hypervisor
    operation refused for a missing feature is made from an `HvError`
    or a `VirtualObjectCreateOutcome`
    (`tarwin-trace/observe/Sources/TarwinObserveSites/SecurityDiagnostics.swift:75`,
    `:82`). `TarwinObserveSites` is imported by its tests only, so no
    refusal of §23.6 is reported by a kernel.
  - §33 rule 5. **Gap, stands:** tvmm still reaches the calls through
    its own `TvmmNativeHypervisor`
    (`tvmm/Sources/TVMM/HypervisorCalls.swift:78`, made at
    `tvmm/Sources/TVMMLinux/HostMachine.swift:212`), not through
    LibTessera's hypervisor domain.
  - §23.8 ("MMIO exit round trip to the VMM and back | ≤ 2 µs",
    "Hypercall handled in the kernel | ≤ 0.5 µs", "Guest CPU-bound
    performance | ≥ 98% of bare metal"). **Gap, with a first
    measurement.** One test measures an exit on Tarwin's run path:
    `vmxRunPathExitBenchmark`
    (`tvmm/tests/TVMMTests/VmxMonitorGate.swift:33`) times a CPUID exit
    handled in the monitor and a port write that goes to the VMM and
    back, and asserts no bound. Run here three times at 6591 (monitor
    image built with `tarwin-hv/tests/VMXMachine/build.sh`, QEMU 6.2
    with KVM and nested VMX on a shared virtual machine, load average
    about 8): 314,387, 327,279 and 318,848 ns for the exit handled in
    the monitor, and 478,584, 348,894 and 354,363 ns for the round
    trip. These are five orders of magnitude over the targets and say
    nothing of them: every VM entry of the monitor is emulated by the
    host's KVM, the round trip includes the gate's shared-memory hop
    in place of a system call (the test's own comment), the exit
    measured is a port write and a CPUID, not an MMIO access and a
    hypercall, and the machine is not a reference device (§34.2). The
    first passing of the run is evidence for the entry of 2620, which
    was "Not run for this audit": the monitor served, and tvmm drove
    `VMXGuestCpu` through 20,000 CPUID exits handled in the
    monitor and 2,001 port exits to the VMM, each of the kind the test
    expects. The Linux boot of that entry
    (`linuxGuestBootsOnTheVmxRunPath`) was not run. Nothing measures
    guest CPU-bound performance, and SVM, aarch64 and rv64 have no
    measurement of any kind.
  - **Gap, new (§8.1 rule 2):** `TarwinHV` does not compile with
    `-no-allocations` since HV-030
    (`tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift:26`, `:50`);
    section 8 has the entry. The statement of the entry of 2973 that
    `check-profile.sh` passes is of 2916.

### §24 The reference virtual machine monitor — Partial

- §24.3: device models under `tvmm/Sources/TVMM/` (`Vsock`, `FileSystem`,
  `Pmem`, `Iommu`, `Audio`, `Rtc`). §24.4: `Checkpoint.swift:43`,
  `MigrationWire.swift:3`.
- §24.1: `tvmm/Sources/TVMM/NativeHypervisor.swift` is the vCPU backend over
  §23.3's calls (exit-record decode, register sets 0 to 3, per-vCPU run loop
  into `TvmmMachineRuntime.service`), tested against a model of the kernel's
  side of the contract.
- §24.2 direct boot on x64: `tvmm/Sources/TVMM/X64BootEnvironment.swift`
  composes the §6.6 entry state (descriptor table, exact identity map,
  register set 3); `DirectBootInstall.swift` installs it and
  `NativeHypervisor.swift` programs it before the entry address.
- §24.1 "over the hypervisor API": `tvmm/Sources/TVMM/HypervisorCalls.swift`
  binds every §23.3 call to the system-call gate;
  `tarwin-hv/tests/TarwinHVPortTests` drives it, the native vCPU and the x64
  entry state through `VirtualMachineCalls` and `IntegerRegisterCalls`.
  `tvmm/Sources/TVMM/NativeMachine.swift` owns a running machine: a thread
  per vCPU, secondaries powered on by the guest, one end for every thread
  (VM-037; `tarwin-hv/tests/TarwinHVPortTests/MachineTests.swift`).
- On a Linux x86-64 host `tvmm run` boots Linux x86-64 guests through the
  same native stack, with the §23.3 call gate answered by KVM
  (`tvmm/Sources/TVMMLinux/KvmGate.swift`, `LinuxGuest.swift`; ACPI tables
  `tvmm/Sources/TVMM/X64Acpi.swift`, direct boot `LinuxBoot.swift`; VM-038
  to VM-042), with secondary x64 vCPUs started by the guest's INIT and
  startup messages (VM-042). That is the device models and the call
  contract on another kernel's hypervisor, not evidence for Tarwin's own.
- §24.2 "Tessera guests boot directly with the Tarwin boot protocol", on the same
  host backend: `tvmm/Sources/TVMMLinux/TarwinGuest.swift` enters the
  Tarwin x64 kernel placed by tarboot's loader
  (`tvmm/Sources/TVMMTarwin/TarwinKernel.swift`) with the handoff block,
  memory map and ACPI root pointer of `DirectBootInstall.swift` (VM-045).
  Run with the composed kernel of `tessera/build/tarwin-kernel`
  (`tvmm/tests/TVMMTests/TarwinGuest.swift`): the kernel admits the handoff
  and crosses to its virtual base (the `virtual` stage), then halts itself
  at the first check of `bootstrapAtVirtualBase`, at the same return
  address as under QEMU with KVM on the same host with
  `tarwin-image-stage`. The cause is not found; the `memory` stage is
  unobserved on tvmm. tvmm verifies neither the image signature nor the
  boot set on this path.
- §24.3 virtio-net, "NAT by default", narrowed (VM-048): the machine has
  a virtio-net device in slot 31 (`HostMachine.swift`, `networkSlot`)
  whose link is tvmm's own NAT (`TVMM/Nat.swift`, `NatStream.swift`;
  host sockets and their poller in `TVMMLinux/NatLink.swift`), and
  `tvmm run` gives every guest one unless `--net none`
  (`TVMMLinux/Run.swift`). A Linux guest takes its lease, pings its
  router, moves eight megabytes each way over TCP, exchanges datagrams
  and is refused where nothing listens
  (`linuxGuestReachesTheHostThroughTheNat`), and keeps the device across
  a snapshot (`linuxGuestKeepsItsNetworkDeviceAcrossASnapshot`); the
  engine's rules are in `tests/TVMMTests/Nat.swift`. "Multi-queue"
  (VM-049): the device has a control queue, the machine offers a pair
  for each vCPU, and a Linux guest with four processors takes four,
  fetches on all at once with each pair's receive queue carrying its
  processor's answers, and changes its receive mode and station address
  (`linuxGuestUsesAQueuePairForEachProcessor`; the device's rules are in
  `tests/TVMMTests/NetworkControl.swift`). **Gaps that stand:** no
  receive-side scaling beyond automatic steering (no `RSS`/hash
  report); no VLAN filter or announce commands; no offload toward the
  guest (no `GUEST_CSUM`/`GUEST_TSO`, no mergeable buffers),
  so the guest receives one MTU-sized frame per buffer; no IPv6 on the
  NAT; "bridged with the Hypervisor resource" has no attachment
  (`--net tap` is refused on the KVM backend) and `NetPolicy`
  (`Network.swift:3`) is still read by nothing; a Tessera guest has no
  driver to use the device with.
- Read at 2456, §24.2 and §24.3 by element: ballooning and free-page
  reporting `tvmm/Sources/TVMM/Balloon.swift:23`, `:71`; topology
  `CpuTopology.swift`; PCIe bridge and MSI-X `PCIBridge.swift`, `MSIX.swift`;
  virtual TPM `VirtualTPM.swift`; block discard and write-zeroes
  `Block.swift:1`; network queue pairs and segmentation offloads
  `NetworkPCI.swift:85`, a bridged attachment refused without the
  `Hypervisor` resource `Network.swift:17`; precise time `Rtc.swift:1`;
  CPU hot-plug `CpuHotplug.swift:13` and its notification log
  `HotplugQueue.swift`.
- **Gaps, read at 2456.** §24.4 "Snapshots of complete machine state to
  TRFS (incremental, using TRFS clones), restore": `Checkpoint.swift:6` is
  the phase machine of a transfer and takes the clone's durability as a
  flag from its caller (`seal`); nothing in `tvmm/Sources` constructs a
  `Checkpoint`, writes machine state to a TRFS file or takes a clone
  (the only source match for TRFS is a comment in `BlockPCI.swift:4`).
  Narrowed at 2648 (VM-044): `tvmm/Sources/TVMM/Snapshot.swift` has the
  snapshot store (`TvmmSnapshotStore.capture` `:212`, `restore` `:385`,
  `remove` `:424`): a memory image, the stopped CPU and device records as
  the migration stream, and a manifest whose rename is the commit; an
  incremental snapshot clones its parent's image through the volume and
  rewrites the dirty runs. The Linux volume is
  `TVMMLinux/SnapshotDirectory.swift:10`, whose `clone` (`:54`) is the
  `FICLONE` request of the host file system. **Gap that stands:** no
  source outside those two files and their tests constructs a
  `TvmmSnapshotStore`, so the `tvmm` executable has no snapshot or
  restore command; the volume is a host directory, not TRFS (no volume
  over `trfs` or over LibTessera's `File.clone` exists), and there is
  none for the macOS host.
  Narrowed again (VM-046): `TVMMLinux/HostMachine.swift` constructs the
  store for the KVM-hosted machine, both ways
  (`HostMachineControl.snapshot`, `HostMachineRestore`), over
  `TvmmNativeMachine.withStoppedCpus` (`TVMM/NativeMachine.swift`), the
  vCPU record of `TvmmNativeCpu.stoppedState` (`NativeHypervisor.swift`,
  x64, HV-028's sets) and the function records of
  `TVMM/StoppedState.swift`; `tvmm run --snapshots <dir> [--restore <id>]`
  (`TVMMLinux/Run.swift`) reaches it. Linux guests under load are
  restored from full and incremental snapshots
  (`tests/TVMMTests/LinuxSnapshot.swift`). **Gaps that stand:** only the
  console, block, network and entropy models give a record, so a machine
  with any other device cannot be snapshotted; aarch64 and rv64 vCPUs give none (no
  register set carries their system state, see the section 23 gaps);
  the volume is a host
  directory, not TRFS; nothing uses the records for live migration yet,
  though the stream they travel in is the migration stream.
  Narrowed again (VM-047): a snapshot now holds each disk the guest can
  write, taken at the same stopped instant, and a restore puts it back
  (`DiskImage.capture`/`revert`, `tvmm/Sources/TVMMLinux/Hosts.swift`;
  `snapshotHoldsTheMachinesDisksAsTheyWereWhenItWasTaken`,
  `diskImageIsCapturedWithItsHolesAndRevertedToWhatWasCaptured`).
  **Gaps that stand:** on a host file system without clones each
  snapshot copies all of each disk's data, not what changed since the
  last; a read-only disk is not captured, so it must be the same file
  at restore.
  §24.4 "per-VM resource limits through its job": no source in `tvmm`
  creates a job or sets a limit. §24.3 virtio-input "multi-touch": the
  device model passes events through (`Input.swift:1`); multi-touch
  contacts are composed only for the Android agent
  (`tvmm/Sources/AndroidWire/Input.swift:206`).
- Gaps: on macOS the `tvmm` executable still runs on Apple's Virtualization
  framework (`tvmm/Sources/tvmm-cli/VZRunner.swift:4`); no guest has run through the native
  backend on a booted Tarwin (§24.1): the system-call binding exists and is
  checked against the kernel's call providers, but the executable does not
  yet compose it and the machine owner with a LibTessera gate, guest RAM
  and threads; x64 application processors wait for the guest's INIT and
  startup messages (VM-042), which on Tarwin the kernel's local APIC model
  answers (`tarwin-hv/Sources/TarwinHV/X64ApicRegisters.swift`, HV-024),
  but that path has run only under KVM's APIC, not Tarwin's; §24.2's UEFI firmware with Secure Boot for other guests
  has no source match in `tvmm`; Venus (§24.3) is absent;
  §24.5 Android has hosted tests only.
- Re-read at 3028, clause by clause, caller by caller (no source of
  `tvmm` changed after 2816). Every public type of `tvmm/Sources` was
  searched for by name in the sources (not the tests) of
  `tessera-packages/tarwin` and `tessera/build`. One function builds a
  machine outside the tests: `HostMachine.run`
  (`tvmm/Sources/TVMMLinux/HostMachine.swift:96`), reached from
  `tvmm run` on a Linux x86-64 host only (`tvmm-cli/main.swift:27` to
  `:35`; on macOS the executable is Apple's Virtualization framework,
  `VZRunner.swift`, whose devices are Apple's and not these models; on
  any other host it prints "this build has no hypervisor backend").
  - What that machine holds (`HostMachine.swift:7` to `:17`, `:158` to
    `:180`): RAM as one aperture from zero, a virtio console in slot 1,
    virtio disks from slot 2 (at most 28), the entropy device in slot 30
    (VM-050), the network device in slot 31, the PCIe bridge with its ECAM
    segment and memory window, the in-kernel local APIC and ACPI power
    control. "Nothing else exists" (`:16`).
  - **Gaps, §24.3.** The device models of every other row are
    constructed by no source outside their own files and the tests:
    `VirtioVsock`,
    `VirtioInput`, `VirtioSound`, `VirtioFS` with its DAX windows,
    `VirtioIOMMU`, `VirtioBalloon`, `VirtioGPU` (`GpuPCI.swift`, with
    `DisplayController`; no `tessera.tvgpu` device and no Venus context
    exist in the package at all), `VirtioPmem` and `VirtioRTC` (the
    "PTP clock" row). The Display row has no caller either:
    `MetalPresentation.swift` is named only by a check tool
    (`metal-present-check`). So of the eleven rows of the table two have
    a device in a machine that runs, and on another kernel's hypervisor.
  - **§24.3 virtio-rng, closed for the KVM-hosted machine** (VM-050):
    every machine has a `VirtioRNG` fed by the host's `getrandom`
    (`EntropySource`, `TVMMLinux/Hosts.swift`), and the device gives a
    stopped-state record. A Linux guest takes it as its hardware random
    source and reads it (`linuxGuestDrawsEntropyFromTheMachine`). **Gaps
    that stand:** the source is the hosting kernel's, not Tarwin's
    `Entropy` path; the Tessera guest has no driver for it.
  - **Gap, §24.3 virtio-blk** ("Multi-queue, discard, write-zeroes;
    images on TRFS with copy-on-write snapshots"): a composed disk has a
    request queue for each guest processor and, when its image is a
    writable regular file, discard and write-zeroes (VM-051;
    `HostMachine.swift` disk composition, `DiskImage.applyBlockRanges` in
    `Hosts.swift`; a Linux guest uses all three in
    `tests/TVMMTests/LinuxBlock.swift`). Standing: the image is a host
    file opened by path (`DiskImage`), not an image on TRFS, and its
    snapshots are tvmm's own (VM-047), not TRFS copy-on-write; requests
    of every queue complete on the machine's one device lane.
  - **§24.2 CPUs** ("Up to the host's count; topology and features
    the configuration selects from the host's"): `HostMachine.run` takes
    at most the host's processor count and gives the guest the feature
    groups the configuration selects of those the host has (VM-052,
    HV-030); the selection is the create word, honoured by the KVM gate
    and by `VMXGuestCpu`, and a Linux guest finds exactly the selected
    groups (`tests/TVMMTests/LinuxCpu.swift`). **Standing**: the guest's
    processors are always cores of one socket; a socket or thread layout
    cannot be selected because the kernel answers the CPUID topology
    leaves from the vCPU index and §23.3's create call carries no
    topology. aarch64 and rv64 feature words are not defined.
  - **§24.2 Memory, closed for the KVM-hosted machine** ("ballooning
    and free-page reporting", VM-053): every machine has a
    `VirtioBalloon` whose host (`MemoryBalloon`, `TVMMLinux/Hosts.swift`)
    returns inflated pages and reported extents to the host through
    `TvmmHostGate.discard`; `HostMachineControl.setBalloon(bytes:)` and
    `memory` are the control surface, and the device gives a
    stopped-state record. A Linux guest reports freed memory, inflates,
    is snapshotted and restored with the balloon up, deflates and reuses
    the memory (`tests/TVMMTests/LinuxMemory.swift`). **Standing:**
    `tvmm run` has no command that changes the balloon of a running
    machine; the Tessera guest has no balloon driver; guest RAM is still
    one memory object of the hosting kernel, not a Tarwin memory object.
  - **§24.3 virtio-vsock, closed for stream sockets on the KVM-hosted
    machine** (VM-054): `TvmmVsockSwitch` (`TVMM/VsockSwitch.swift`) is
    the host side the device model left open, and a machine configured
    with sockets has the device (`HostMachine.swift`, slot 28) joined to
    Unix sockets of one directory (`TVMMLinux/SocketPorts.swift`,
    `tvmm run --sockets`). A Linux guest connects to a host port, is
    refused where nothing listens, serves a host program, and is told
    its connections are gone in a machine restored from a snapshot
    (`tests/TVMMTests/LinuxSockets.swift`). "Seqpacket" (VM-056): the switch
    keeps connections of messages, joined to Unix seqpacket sockets at
    the same ports and to `<dir>/guest-messages`; a Linux guest
    exchanges short and long messages both ways
    (`linuxGuestAndHostExchangeMessagesThroughSockets`). **Standing:**
    the Tessera guest has no socket driver; the §24.5 Android
    agent that would use the channel does not exist.
    Read against its sources at 7531; it stands (slot 28 is
    `HostMachine.socketSlot`, `:213`; the transport reset of a restored
    machine is `:539`). The row VM-054 of `decisions.md` says section
    24.3 lists virtio-vsock with the words "Stream and seqpacket"; the
    specification's row is "virtio-console, virtio-rng, virtio-vsock"
    with an empty note and no file of the roadmap folder has those
    words, so the socket types are the decision's choice, not a
    requirement it quotes. Its tests were not run here.
  - **§24.2 Memory, RAM past the device window on the KVM-hosted
    machine** (VM-055): a machine with more RAM than fits below
    0xE000_0000 has the rest at 4 GiB (`HostMachine.ramAperture`,
    `TVMMLinux/HostMachine.swift`). `GuestAperture` (`TVMM/Virtqueue.swift`)
    carries the window as a gap that `containsSpan` and
    `machineAperturesOverlap` honour, so no device model takes a buffer
    in or across it; the Linux memory map, the Tarwin boot memory map
    and the device tree's `memory` node name both parts. A Linux guest
    with 5 GiB finds all of it, fills buffers above 4 GiB from its disk,
    and a machine restored from an incremental snapshot still holds them
    (`tests/TVMMTests/LinuxMemory.swift`, `RamGap.swift`). A Tessera guest's direct
    boot places the kernel, boot set and handoff below the window and
    hands the kernel a map with the RAM above it
    (`tests/TVMMTests/TarwinGuest.swift`). **Standing:** no Tessera
    kernel has yet used memory above 4 GiB under tvmm (it stops before
    its `memory` stage); the VMX monitor gate has not been run with a
    machine this large.
  - **Gap, §24.2 Firmware.** "a virtual TPM": `VirtualTPM` is named only
    by `VirtualTPMFIFO.swift`, which nothing constructs, and neither
    `X64Acpi.swift` nor `MachineFirmware.swift` describes a TPM to the
    guest; so no guest, Tessera or other, has one. "other guests boot
    UEFI firmware built through KLF, with Secure Boot": `Run.swift:12`
    refuses a run without `--kernel` ("Firmware boot off the first
    volume needs the UEFI firmware build"); Linux is entered by its boot
    protocol (`LinuxBoot.swift`), which is not firmware. For a Tessera
    guest see open question 23: `TarwinGuest.run` enters the kernel with
    a boot set it has not verified and measures nothing.
  - **Gap, §24.2, aarch64 and rv64.** `HostMachine.run` creates an x64
    machine (`:127`, `architecture: .x64`). `ArmMachineFirmware`
    (`MachineFirmware.swift`, the device tree of an Arm machine) is
    constructed by nothing, and `ArmPsciMachine` only inside
    `MachineRuntime.swift`, which the one composer reaches for x64. No
    source describes an rv64 machine. So tvmm has no machine for two of
    the three architectures of §5.1.
  - **Gaps, §24.4.** "restore" and "Snapshots": as recorded at 2648,
    `TvmmSnapshotStore` and `LinuxSnapshotDirectory` are constructed by
    nothing outside their files and tests, and `RunSpec`
    (`TVMMHost/RunSpec.swift:12` to `:16`) has `run` as its only command.
    "live migration between hosts": the stream, its authentication and
    the receivers (`MigrationWire.swift`, `MigrationStateWire.swift`,
    `MigrationAuthentication.swift`, `MigrationTransport.swift`) are
    functions over bytes; no source opens a connection, sends a running
    machine's memory or reads the dirty log of §23.3 for it (the only
    reader of `MigrationDirtyRunIterator` is the snapshot store), and
    `Checkpoint` is named only by those files and `Snapshot.swift`.
    "device and CPU hot-plug": `CpuHotplugController` is held by
    `TvmmMachineRuntime`, but `MachineHotplugQueue`
    (`HotplugQueue.swift`) is constructed by nothing and no command or
    control channel of the executable asks for a CPU or a device, so
    nothing is ever plugged; there is no device hot-plug source besides
    that queue. "per-VM resource limits through its job": stands as read
    at 2456.
  - **Gap, §24.5.** `AgentChannel`, `AndroidBridge`
    (`Android.swift`, `AgentChannel.swift`) and the guest side
    `GuestWindows` (`AndroidAgent/GuestWindows.swift`) are constructed
    by nothing outside the tests. `tvmm/ANDROID.md` states the rest:
    "AOSP integration, compositor and Binder hooks, authenticated
    transport, scoped host services, a bootable Android image and a
    physical run are still required." No `tvmm` configuration is an
    Android guest.
  - §24.1 "over the hypervisor API": `VmxMonitorGate`
    (`TVMMLinux/VmxMonitorGate.swift`) answers the §23.3 call gate with
    Tarwin's own `VMXGuestCpu` running as the kernel of a nested
    QEMU/KVM machine (`tarwin-hv/tests/VMXMachine`), calls travelling as
    the train's words through a mailbox. It is constructed only by
    `tests/TVMMTests/VmxMonitorGate.swift`: the nearest evidence that
    tvmm's machine runs over Tarwin's hypervisor code, in a test
    composition and on x64 only. Not run here.
  - Not rerun in this round: the Tessera guest test
    (`tests/TVMMTests/TarwinGuest.swift`, which needs a composed x64
    kernel in `TVMM_TARWIN_KERNEL`). Its halt at the first check of
    `bootstrapAtVirtualBase` stands as last observed; since 2983 a
    kernel that passes that check and faults later would panic and
    reset instead (§30).
- Folded at 6511 (FZ-025, the change of 6381; read, not run), §24.2
  Network ("NAT through the host's stack"). The fuzz target `tvmm-nat`
  (section 34) lists two open findings against `TvmmNat`
  (`conformance/fuzz/README.md:79`, `:80`), both read here in the
  source and still there:
  - `frame-longer-than-asked`: `segment(of:maximumBytes:)`
    (`tvmm/Sources/TVMM/NatStream.swift:406`) returns a connection's
    answer and bare acknowledgments whatever the buffer, and a buffer
    of 54 bytes or fewer makes `receiveFrame`'s loop over ready streams
    (`tvmm/Sources/TVMM/Nat.swift:266`–`:278`) take the same stream
    again without end. `VirtioNet` always passes the link's frame
    limit, so no guest reaches it today; any other caller of the
    public interface does.
  - `frame-from-guest-address`: `refuse` (`NatStream.swift:131`)
    answers a segment the guest addressed to its own address through
    the router with a reset carrying the guest's address as source.
  Neither changes the status of the section.

- Folded at 7266 (FZ-026, the change of 7133; read, not run), §24.4
  ("live migration between hosts"). The fuzz target `tvmm-migration`
  (section 34) is the hostile peer of tvmm's migration streams: memory
  frames, stopped-state frames and authenticated envelopes
  (`tvmm/Sources/TVMM/MigrationWire.swift`, `MigrationStateWire.swift`,
  `MigrationAuthentication.swift`, `MigrationTransport.swift`), judged
  by a reader and writer written from VM-024 and by the harness's own
  SHA-256 and HMAC, never by tvmm's encoder. It lists no open finding
  (`conformance/fuzz/README.md`, "Open findings"), which is evidence,
  on a host, that a refused frame moves nothing in the receivers.
  **Gap that stands** (§24.4 entry "Gaps, §24.4" above): the receivers
  and the emitters still have no caller outside their tests and this
  harness; no monitor starts or accepts a migration. The two `tvmm-nat`
  findings of the entry above are still listed (`README.md:79`, `:80`).

- Re-read at 7358, clause by clause, caller by caller (last at 3028;
  the newest decision of `tvmm` is still VM-053). The names of the
  entry above were searched again in the sources, not the tests, of
  `tessera-packages/tarwin` and `tessera/build`. Three statements
  above are out of date; the rest stands.
  - **§24.4 "Snapshots" and "restore"**: the sentence of the 3028
    re-read, "`TvmmSnapshotStore` and `LinuxSnapshotDirectory` are
    constructed by nothing outside their files and tests", no longer
    holds, as the VM-046 lines above it say. `tvmm run --snapshots
    <dir>` builds a `LinuxSnapshotDirectory` and a `HostMachineControl`
    (`TVMMLinux/Run.swift:39` to `:48`, `SnapshotService` `:84`), each
    `SIGUSR2` sent to the process takes a snapshot of the running
    machine, incremental where the host file system clones a file and
    full where it does not (`:118` to `:139`), and `--restore <id>`
    starts from one (`HostMachineRestore`;
    `TVMMLinux/HostMachine.swift:410` constructs the store to restore,
    `:565` to capture, `:520` a `Checkpoint`). What stands: `run` is
    the only command (`TVMMHost/RunSpec.swift:13` to `:17`), the
    request is a signal and not a control channel, the volume is a
    host directory and not TRFS, and only the KVM-hosted x64 machine
    with console, block, balloon, entropy and network devices can be
    snapshotted.
  - **§24.3 Display**: `MetalPresentation.swift` is no longer named by
    a check tool; `Package.swift` has no `metal-present-check` target
    and only `tests/TVMMTests/MetalPresentationTests.swift` constructs
    a `MetalPresentation`. The row still has no caller.
  - **§24.2 Firmware**: the refusal of a run without `--kernel` is now
    at `Run.swift:12` to `:15` and reads "the KVM backend boots a
    kernel image directly: --kernel is required"; the comment beside
    it still says firmware boot "needs the UEFI firmware build". No
    UEFI firmware, Secure Boot or virtual TPM reaches a guest:
    `VirtualTPM` is named only by `VirtualTPM.swift` and
    `VirtualTPMFIFO.swift`, and `VirtualTPMFIFO` by its own file.
  - §24.2 "Tessera guests boot directly with the Tarwin boot
    protocol": the executable reaches it, `tvmm run --kernel <tarwin
    kernel> --boot-set <set>` (`RunSpec.swift:84` to `:86`,
    `Run.swift:50` to `:62`, `TarwinGuest.run`). The boot set is
    copied into guest memory whole (`TVMMTarwin/TarwinKernel.swift:112`
    to `:150`); no source of `TVMMLinux/TarwinGuest.swift` or
    `TarwinKernel.swift` verifies a signature or measures anything, so
    open question 23 stands.
  - §24.2 Bus ("One PCIe host bridge with MSI and MSI-X; all devices
    are virtio 1.3 over PCI"), read for the first time by clause: a
    function carries a 64-bit single-message MSI capability and MSI-X
    (`TVMM/PCIFunction.swift:132`, `MSIX.swift`), the machine has "no
    legacy platform devices, no interrupt lines"
    (`HostMachine.swift:14` to `:18`), and a driver that does not
    accept `VERSION_1` is refused (`PCICommon.swift:44`, `:45`), so no
    legacy virtio device exists. Present for the KVM-hosted machine.
  - The machine of `HostMachine.run` (`HostMachine.swift:219`) is as
    listed, with the balloon in slot 29 (`:210` to `:212`), at most 27
    disks (`:231`), and x64 only (`:255`, `:266`). The constructors
    outside a model's own file are still `HostMachine.swift` and
    `Hosts.swift` for `VirtioConsole`, `VirtioBlock`, `VirtioBalloon`,
    `VirtioRNG` and `VirtioNet` (with `NatLink.swift`); `VirtioVsock`,
    `VirtioInput`, `VirtioSound`, `VirtioFS`, `VirtioIOMMU`,
    `VirtioGPU`, `VirtioPmem` and `VirtioRTC` have none. So four of the
    eleven rows of §24.3's table name a device in a machine that runs
    (virtio-blk, virtio-net, virtio-balloon, and virtio-console and
    virtio-rng of the row they share with virtio-vsock), all on
    another kernel's hypervisor. `ArmMachineFirmware`, `MachineHotplugQueue`,
    `AgentChannel`, `AndroidBridge`, `GuestWindows` and
    `VmxMonitorGate` are still constructed by no source outside their
    files and the tests; no source of `tvmm` names a job, `tvgpu` or
    Venus. `ANDROID.md:9` still lists what §24.5 lacks.
  - Not run here: every test of `tvmm` (they need Linux guest images
    or a composed kernel). The section stays Partial.

- Folded at 7724 (FZ-027, the change of 7582; read, not run), §24.3
  ("virtio-fs" among the devices the monitor provides): the fuzz
  target `tvmm-fs` (`conformance/fuzz/Sources/TvmmFuzz/FsGuestFuzz.swift`,
  with a host model and a reference of its own) drives `VirtioFS`
  from a hostile guest. It lists two open findings
  (`conformance/fuzz/README.md:82`, `:83`), both one defect of the
  device: it advertises more than its transport accepts.
  - **Gap, `advertised-write-size-refused`:** INIT answers
    `max_write` of 1 MiB (`VirtioFS.maximumWrite = DeviceIoLimit.bytes`,
    `tvmm/Sources/TVMM/FileSystem.swift:230`; `DeviceIO.swift:4`), and
    `transfer` refuses a chain whose device-readable part is over
    1 MiB (`FileSystem.swift`, `transfer`). A WRITE of `max_write` bytes is 80
    bytes of headers more, so the request the device said it takes
    returns `.invalid` and breaks the request queue.
  - **Gap, `advertised-read-size-refused`:** INIT advertises
    `max_pages` of 256 (`:399`); a READ answered into 256 pages needs
    16 bytes of `fuse_out_header` more than the transport accepts
    (the guard on the device-writable part, `:423`).
  - A Linux guest writes and reads in units of `max_write` and
    `max_pages` when it can, so a large sequential write or read of a
    shared directory can hit either. The harness's tests subtract
    both names from what they fail on
    (`conformance/fuzz/tests/TvmmFuzzTests/TvmmFsFuzzTests.swift:7`).
    The section stays Partial.

- At 7912. The entry VM-055 wrote in "§24.2 Memory" above (the change
  of 7857) was read against its sources and stands:
  `HostMachine.ramAperture` is
  `tvmm/Sources/TVMMLinux/HostMachine.swift:217`, and the tests it
  names are `tests/TVMMTests/LinuxMemory.swift` and `RamGap.swift`
  (not run here). The specification gives guest RAM no guest-physical
  layout, so the gap at 0xE000_0000 is the decision's choice. Folded
  (the change of 7840; read, tests not run): `VsockSwitch`
  (`tvmm/Sources/TVMM/VsockSwitch.swift`) no longer loses the bytes a
  guest has not yet read when the host closes its end of a
  virtio-vsock stream (§24.3, the row "virtio-console, virtio-rng,
  virtio-vsock"); it has no decision row and changes no status.

### §25 Security — Partial

- §25.2: gated writer `tarwin-security/Sources/TarwinSecurity/GatedWriter.swift:2`;
  record layouts and write invariants for code-signing state, entitlement
  records and rights of resources
  `tarwin-security/Sources/TarwinSecurity/ProtectedRecords.swift` (SE-049);
  page-in against a protected code-signing record
  `tarwin-loader/Sources/TarwinLoader/ProtectedCodeSigningState.swift` (LD-120);
  PKS access `tarwin-arch-x64/Sources/TarwinArchX64/ArchitecturalPrimitives.swift:71`.
  Since 2547 the hosted machine has the architecture's pieces of §25.2.1:
  `HostedProtectedMemory`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ProtectedMemory.swift:61`),
  pages the kernel sees read-only, changed only through the calling CPU's
  one-page writable alias with interrupts masked. Since 2573 they are
  composed with the gate: `HostedProtectedData`
  (`tarwin-security/hosted/Sources/TarwinSecurityHosted/ProtectedData.swift`,
  SE-058) keeps the code-signing table, the entitlement table and the
  resource directory in such pages, with one `GatedWriter` per CPU and
  stores from several CPUs ordered; its tests run image lifetimes,
  entitlement narrowing, the directory seal and stores from four CPUs at
  once, and check that the host refuses a write to the pages outside the
  gate. Page-in of signed code runs against those records in
  `tarwin-loader/hosted/TarwinLoaderProtected` (`HostedProtectedData.pageIn`,
  LD-123), tested from four CPUs with one handed a modified page.
  `HostedImageLoader(space:cache:codeSigning:)` (LD-124) names every image
  it loads in those records, maps only executable bytes that page-in
  prepared, and unloads the instance when the last loader holding it is
  closed (`ProtectedLoadTests`, `ProtectedLoadBenchmarks`). It pages an
  image's code in once, when the instance is made, since the hosted loader
  maps eagerly and keeps the pages resident. The composition itself is
  machine-generic and can enter a kernel image: `KernelProtectedData<Port>`
  (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift`,
  SE-059) over a `ProtectedMemoryPort`, allocation-free Embedded Swift for
  the three targets (`security-kernel/check-embedded.sh`);
  `HostedProtectedData` is that type over the hosted port. Page-in and
  image naming over it are in
  `tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ProtectedPageIn.swift`
  (LD-125), and `recordProcess`
  (`loader-kernel/Sources/TarwinLoaderKernel/ProcessEntitlements.swift`,
  LD-126) stores the entitlements the loader admitted as the process's
  protected record and returns the word process creation takes. Not yet
  composed: the linked kernel constructs no `KernelProtectedData`. The
  ports for real hardware exist (SE-060): the per-CPU alias and the
  protection key in
  `tarwin-security/security-kernel/Sources/TarwinSecurityKernel/HardwarePorts.swift`,
  their instructions in `tarwin-security/ports` (alias on the three ISAs,
  PKS on x64), run on QEMU by the `security-protected-data` suite of
  `tarwin-security/tests/SecurityExecutionProbe` (alias on aarch64, x64
  and rv64; key on x64). Arm permission overlays are not used: the
  aarch64 package keeps POE off. No kernel image builds a port. Also,
  no process-creation path calls `recordProcess` or
  `KernelProtectedData.prepareProcess` (LD-127), and the hosted kernel
  (`tessera/build/tarwin-hosted`) does not construct the protected data
  and still uses `HostedImageLoader(space:cache:)`, which maps verified
  segments without it.
- Folded at 5046 (AH-049, the change of 5006; read, tests not run),
  §25.2 and §25.2.1 ("with FEAT_S1POE permission overlays where
  present", "with PKS where present"): the hosted machine has
  protection keys
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ProtectionKeys.swift`).
  `installProtectionKeys(count:)` (`:96`) gives a machine 2 to 16 keys
  once; each CPU has a register of two bits a key that only it loads
  and obeys; `HostedKeyedMemory` (`:158`) is pages under one key, read
  through a view that is always read-only and written only through
  `store`, which checks the calling CPU's register, so the cost of a
  gated write does not grow with the memory under the key; and
  `HostedProtectionKey` (`:244`) has the members of
  `ProtectionKeyHardware`
  (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/HardwarePorts.swift:166`),
  which a test of the package asserts by a protocol of the same shape
  (`Tests/TarwinArchHostedMachineTests/ProtectionKeyTests.swift:10`,
  eight tests). **Gap:** nothing outside `tarwin-arch-hosted` names
  `HostedProtectionKey`, `HostedKeyedMemory` or
  `installProtectionKeys`; `tarwin-arch-hosted` does not depend on
  `tarwin-security`, so the type does not conform to
  `ProtectionKeyHardware` and no source makes it a port of
  `KernelProtectedData`. The gaps above stand: no kernel, hosted or
  linked, constructs the protected data.
- §25.3: page-in verification
  `tarwin-loader/Sources/TarwinLoader/NativeCodeFaultState.swift:23`;
  revocation `tarwin-security/Sources/TarwinSecurity/Revocation.swift:1`.
- Corrected at 2839 (TW-038): §25.4 now lists `tessera.power.wake` and
  `tessera.power.wakelock`. The kernel checked both without the list
  having them: the `Wake` option of `Timer.set`
  (`tarwin-ipc/Sources/TarwinIPCObservers/TimerObjects.swift:401`),
  `Power.scheduleWake` and a `Cpu` or `Network` `WakeLock.acquire`
  (`tarwin-power/Sources/TarwinPower/PowerCalls.swift:202`, `:152`;
  PW-033, PW-035). Since SE-061 `kernelEntitlementTranslation`
  (`tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift`)
  gives the two names bits 10 and 11, the object layer's mask carries
  them (`tarwin-object/Sources/TarwinObject/Entitlements.swift`
  `powerWake`, `powerWakeLock`), and the decisions are
  `wakeSourcePermitted` and `systemWakeLockPermitted`
  (`tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift`).
  **Gap:** nothing calls the two decisions: `PowerCallHost.holds` and
  `TimerCaller.wakeEntitled` are still answered only by test hosts and by
  a flag of the hosted kernel that nothing but a test sets
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Storage.swift:60`);
  this is gap (1) of the next entry.
- §25.4 by entitlement, read at 2494: the signed note becomes a mask in
  `kernelEntitlementTranslation`
  (`tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift`,
  SE-054), one table for every kernel-enforced name: either realtime
  spelling sets the `Deadline` bit (TW-025), `tessera.driver` sets bit 8,
  and `tessera.network.raw` sets bit 9 in a system-profile image and
  refuses any other image that names it (TW-029). The loader returns that
  mask from execution admission
  (`tarwin-loader/Sources/TarwinLoader/ExecutionAdmission.swift`
  `LoaderExecutionAdmission.admitted`, LD-121). The decisions are
  `deadlineSchedulingPermitted`, `virtualMachineCreationPermitted`,
  `extendedMemoryFootprintLimitPermitted` and
  `driverMemoryOperationPermitted` (`EntitlementOperations.swift`),
  `networkEndpointCreationPermitted` (`SandboxAuthority.swift`) and the
  Ember query `emberEntitlementGranted` (`CanonicalEntitlements.swift`).
  The intersection with the job ceiling (§9.5) is
  `tarwin-object/Sources/TarwinObject/Entitlements.swift:43`.
  **Gaps.** (1) No kernel composition passes the admitted mask on: the
  packages that enforce an entitlement read a word from their call
  context (`callerEntitlements()` in
  `tarwin-mm/Sources/TarwinMM/MemoryCalls.swift:32` and
  `tarwin-net/Sources/TarwinNet/EndpointCalls.swift:14`, a flag in
  `tarwin-hv/Sources/TarwinHV/Guest.swift:80` and
  `tarwin-sched/Sources/TarwinSched/BootstrapCPU.swift:625`), and process
  creation does not fill that word from `LoaderExecutionAdmission`. The
  hosted kernel answers from the launch request's string set
  (`tessera/build/tarwin-hosted/Sources/TarwindKernel/EndpointRegistration.swift:16`,
  `MemoryObjects.swift:152`), not from the image. (2) The bit assignment
  is written twice, in `TarwinObject/Entitlements.swift:4` and in
  `TarwinSecurity/CodeImage.swift:72`. They agree on bits 0 to 11, and
  `tarwin-security/tests/EntitlementParityTests` holds them together:
  each governed name, translated from a signed note, passes the object
  layer's check for its own authority and no other. (3) TW-032 (2524),
  `tessera.driver` "granted only to images of profile `system` or
  `driver`", is implemented since SE-055: `kernelEntitlementPermitted`
  (`tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift:382`)
  refuses whole a signed note that names it in an image of another
  profile, and `LoaderExecutionAdmission` refuses the image (tests
  `testDriverEntitlementIsReadOnlyFromSystemAndDriverImages`,
  `testDriverClaimAdmitsOnlySystemAndDriverImages`).
- §25.5: installation kind, developer mode and debug image in the
  attestation statement
  `tarwin-security/Sources/TarwinSecurityService/Attestation.swift:36`,
  `AttestationTranscript.swift:123`.
- §25.6: `tarwin-security/Sources/TarwinSecurityService/TpmAttestationQuote.swift:203`;
  DICE certificate chain `tarwin-security/Sources/TarwinSecurity/DiceAttestation.swift:1`.
  §25.7: key objects `tarwin-security/Sources/TarwinSecurity/Keys.swift:14`;
  in-kernel keyring and its operations
  `tarwin-security/Sources/TarwinSecurity/Keyring.swift:60`.
  ML-DSA-65 key generation and signing for kernel-held keys
  `tarwin-security/Sources/TarwinSecurity/MLDSA65Signing.swift:1`.
- §25.8: prediction barrier on process switch
  `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:431`.
  The model table's class half `tarwin-security/Sources/TarwinSecurity/CpuMitigationTable.swift`
  covers every model the aarch64 and x64 entry-sequence halves know
  (SE-050), held together by
  `conformance/tests/SecurityConformanceTests/SpeculationModels.swift`.
  Machine-wide admission against the table
  `tarwin-security/Sources/TarwinSecurity/SpeculationAdmission.swift`
  (SE-051; no boot path calls it yet). At 2523 the hosted machine models
  the predictor state and the same boundaries (AH-023,
  `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Speculation.swift`:
  `hostedSpeculationAdmission` `:103`, `admitSpeculation` `:154`,
  `crossProcessBoundary` `:223`; the entry mitigation is applied in
  `takeException` on entries from user mode). **Gap:** none of the three
  is called outside `tarwin-arch-hosted`; the hosted kernel
  (`tessera/build/tarwin-hosted`) admits no CPU and takes no barrier
  between jobs.
- §25.2, §34.1 "Security" on target:
  `tarwin-security/tests/SecurityExecutionProbe/run.sh` runs the freestanding
  security module in a bare-metal guest for each ISA with the hardware
  controls on: kernel access to and execution of user pages, the
  `UserCopyGate` window, and page-table edits through `GatedWriter` against
  tables the hardware is walking, on all three; forged return address,
  mid-function indirect branch and code-pointer substitution on aarch64
  only. On x64 and rv64 those three report `not-run` (QEMU has no CET,
  Zicfiss or Zicfilp). It also installs the stack guard through
  `installKernelStackGuard` and overruns a protected frame, which reaches
  the runtime's `__stack_chk_fail` on all three; the failure entry there is
  the probe's, not the panic package's.
- §25.8 "no kernel data accessed speculatively from user-controlled indices
  without masking": the mask
  `tarwin-security/Sources/TarwinSecurity/SpeculativeIndex.swift` (SE-052),
  held to straight-line code on the three targets by
  `tarwin-security/check-speculation-index-embedded.sh`. It is applied to the
  keyring's slots (`tarwin-security/Sources/TarwinSecurity/Keyring.swift`
  `index(of:)`) and the resource-rights directory
  (`tarwin-security/Sources/TarwinSecurity/ProtectedRecords.swift`
  `firstWord(ofSlot:)`). No other kernel package calls it: handle tables,
  syscall dispatch, descriptor and port tables and every other read indexed
  by a value from user space are still unmasked, and nothing lists those
  reads or checks that each is masked.
- §34.1 "speculative-execution test suites per CPU model":
  `tarwin-security/tests/SpeculationExecutionProbe/run.sh` (SE-053) runs on
  an x64 host's own CPU under KVM: the model has a mitigation-table row,
  admission refuses it without index masking, a bounds-check-bypass attack
  recovers a secret through an unmasked table read and nothing through the
  masked one, and (SE-062) a branch-target injection across a switch
  recovers a secret from a victim whose switch did nothing and nothing from
  one whose switch wrote the prediction barrier. One model per run
  (observed here: Intel family 6 model 94: 16 of 16 bytes without the
  barrier, none with it); no run on any other supported model, none on
  aarch64 or rv64, and no attack on the user-to-kernel, return,
  store-bypass, guest or sibling-thread classes. When a control attack is
  not observable the case is `not-run`. **Gap:** under KVM on that machine
  a write of zero to `IA32_PRED_CMD` ends the attack as the barrier does
  (the row is `not-attributed`), so the barrier bit has not been told apart
  from the hypervisor exit that carries it; and attacker and victim are two
  uses of one branch in one guest, not two processes switched by the
  kernel.
- Gaps: no kernel path yet keeps its state in the protected records of
  §25.2: process start does not allocate a code-signing or entitlement
  record, and `tarwin-object`'s `ResourceDirectory` and entitlement masks
  are ordinary kernel memory; §25.8 "Core scheduling: SMT siblings run threads of the same job or
  idle" exists as scheduler code that no kernel runs (`SchedulerCoreTopologyBuild.build`, `tarwin-sched/Sources/TarwinSched/CoreTopology.swift:92`, is called only from its tests; see §12); the stack protector of §25.2 has a
  runtime and a build gate
  (`tarwin-security/stack-protector/StackProtectorRuntime.swift`,
  `tarwin-security/check-stack-protector-embedded.sh`). The linked kernel
  seeds `__stack_chk_guard` from the boot seed before any protected frame
  returns (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift`
  `bootstrapAtPhysicalPlacement`, IM-014) and its build does not disable
  the protector, but its `__stack_chk_fail` halts the processor instead of
  raising the `TARWIN-P` panic of §30.1, it does not go through
  `installKernelStackGuard`, and the panic package does not define
  `tarwin_stack_check_failed`; the probe and guest build scripts still pass
  `-Xfrontend -disable-stack-protector` (for example
  `conformance/e2e/build-guest.sh`). Since 2550 the linked kernel has
  forward-edge protection of its own code (IM-016; what remains is under
  §13.14 above: rv64 enabling, x64 not run), but x64 supervisor shadow
  stacks are still not activated (its README), against §25.2; the compile-service role of §25.3 rule 1 is
  not wired into process start (see §7).

- Re-read clause by clause, caller by caller, at 3633. Searches were
  made in the sources (not the tests, the fuzz targets, the probes or
  `conformance/`) of every package and of `tessera/build`. Changes of
  fact against the entries above:
  - §25.2, row "Heap and stack safety" ("stack protector"): the last
    entry above is out of date. The linked kernel's `__stack_chk_fail`
    (`tessera/build/tarwin-kernel/Sources/TarwinKernelAsm/Platform.S:84`,
    `:169`, and the rv64 routine after `:244`) no longer halts: it moves
    to the image's boot thread stack and enters
    `tarwin_stack_check_failed`, which `tarwin-panic` now defines
    (`tarwin-panic/Sources/TarwinPanicEntry/PanicEntry.swift:328`) as
    the `TARWIN-P0003` panic of TW-028 (section 30 above has the run).
    What stands: the guard is seeded by the kernel's bootstrap and not
    through `installKernelStackGuard`, which has no caller outside
    `tarwin-security/stack-protector`; and 64 build scripts of probes, guests
    and firmware stages still pass `-disable-stack-protector` (among
    them
    `conformance/e2e/build-guest.sh`, `conformance/guest/build.sh`,
    `tarboot/soc/build.sh` and `libtessera/Tests/embedded.sh`), so the
    conformance guest and tarboot's SoC stage run without it.
  - §25.2.1 and §25.4: `KernelProtectedData` is still constructed only
    by `HostedProtectedData`
    (`tarwin-security/hosted/Sources/TarwinSecurityHosted/ProtectedData.swift`);
    neither `tessera/build/tarwin-kernel` nor
    `tessera/build/tarwin-hosted` names either type. Process creation
    has moved: `Process.create` in the kernel call context
    (`tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift:187`)
    asks its machine to load the executable through
    `ProcessLaunchMachine.prepareProcess` (`:61`) and gives the new
    process the executable's signed entitlements narrowed by the
    request (`image.executableEntitlements & request.entitlements`,
    `:202`). So gap (1) of the §25.4 entry is now a missing conformer:
    the one `ProcessLaunchMachine` is the test host
    (`tarwin-syscall/providers/Tests/TarwinCallKernelTests/Host.swift:502`),
    and nothing joins that boundary to the loader's
    `KernelProtectedData.prepareProcess`
    (`tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ImageInstance.swift:189`).
    Its caller is now the loader's `KernelProtectedData.launchExecutable`
    (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageProcessLaunch.swift`,
    LD-137), which a `ProcessLaunchMachine` conformer would call; no
    conformer in a kernel composition does yet.
  - §25.4, the decisions: `deadlineSchedulingPermitted`,
    `virtualMachineCreationPermitted`,
    `extendedMemoryFootprintLimitPermitted`,
    `driverMemoryOperationPermitted`, `wakeSourcePermitted`,
    `systemWakeLockPermitted`, `networkEndpointCreationPermitted` and
    `emberEntitlementGranted` are each named by one source file, the
    one that defines it. Every enforcing package still reads a word or
    a flag from its own call context. The hosted kernel's wake
    entitlement is `process.hasPowerWakeGrant`
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/TimerIntegration.swift:70`).
  - §25.3 rule 3, the trust-store table, was not cited above: it is
    `signerPermitted`
    (`tarwin-security/Sources/TarwinSecurity/Trust.swift:21`), by role
    (`release`, `device`, `developer`, `enrolledPlatform`) and purpose,
    with "valid at most 182 days" at `:39` and, for the certificate
    itself, in `tarboot/Sources/Tarboot/Signing/CertificateChain.swift:316`,
    and the user-enrolled key limited to boot sets and system images on
    a standard installation at `:43`.
  - §25.8 "without masking": `speculationSafeIndex` has a third user,
    the protected record tables
    (`tarwin-security/Sources/TarwinSecurity/ProtectedRecordTables.swift:140`,
    `:270`), with the keyring (`Keyring.swift:94`) and the resource
    directory (`ProtectedRecords.swift:323`). No package outside
    `tarwin-security` calls it, as before. The three hosted speculation
    functions are still named only in `tarwin-arch-hosted`.
  - **Gap, §25.6 and §25.7, new in this reading.** §25.7 has "Keys are
    kernel key objects that are never exported in clear" and
    "Cryptographic operations with key objects run in the kernel (or in
    the secure element when it holds the key), and their results, never
    the keys, are returned"; §25.6 has "Applications request attestation
    through LibTessera". The keys exist as `KernelKey`
    (`tarwin-security/Sources/TarwinSecurity/Keys.swift`) over the
    slots of `KernelKeyring` (`Keyring.swift:62`: install, generate,
    derive, wrap, unwrap, lock, unlock, authenticate, sign), and the
    statement in the module `TarwinSecurityService`
    (`tarwin-security/Sources/TarwinSecurityService/Attestation.swift:57`,
    `AttestationTranscript.swift`, `DiceAttestationQuote.swift`,
    `TpmAttestationQuote.swift`), which no source outside
    `tarwin-security` imports. Nothing can reach either from a
    process: no source constructs a `KernelKeyring` outside tests; the
    call table (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`)
    has no call whose name holds key, attestation, security or seal;
    `tarwin-object` has no key kind; and LibTessera's sources name
    attestation only as a field of the system diagnostics
    (`libtessera/Sources/LibTesseraNative/Diagnostics.swift:43`). The
    specification gives them no way either: open question 25.
  - Everything else in the entries above was searched again and stands:
    no boot path admits a CPU against the mitigation table, no kernel
    runs core scheduling, x64 supervisor shadow stacks are not activated
    (`tessera/build/tarwin-kernel/README.md:91`), and the compile-service
    role (`tarwin-security/Sources/TarwinSecurity/CompileService.swift`)
    is named outside that file only by `ExecutableMappings.swift` and
    `Trust.swift` of the same module.

### §26 Power and thermal management — Mechanism

- §26.1: `tarwin-power/Sources/TarwinPower/SystemSleep.swift:3`; the state
  table and connected-standby maintenance phases `PowerState.swift`. §26.2:
  `Wake.swift:9`, `WakeSources.swift`. §26.4: `Thermal.swift:2`; thresholds
  from firmware trip points `ThermalFirmware.swift`. §26.5:
  `EnergyLedger.swift:6`. §34.1 Power suite: the cycle runner, the
  `SuspendPlatform` boundary and the `power.10000-cycles` counter record
  `SuspendCycleSuite.swift`.
  The kernel side of `Power.read`, `WakeLock.acquire` and
  `Power.scheduleWake` (authority, timeout policy, completions):
  `PowerCalls.swift`.
  The provider's `PowerCallContext` over that backend (one pinned
  `PowerCallState`, a `PowerCallBridge` per trapping process):
  `tarwin-power/Sources/TarwinPowerCalls/PowerCallBridge.swift`.
  CPU idle states ("CPUs in their deepest idle state", and the states
  §12.7's governor chooses from), read at 2529:
  `tarwin-power/Sources/TarwinPower/IdleStates.swift` (`CPUIdleStateSet`
  from devicetree `idle-states`, ACPI `_LPI` or `_CST`; `suspendState`;
  `IdleResidencyBook`) and `schedulerStates` in
  `SchedulerPowerPolicy.swift`, which hands the same table to
  `selectIdleState`. Devicetree `idle-states` and `thermal-zones` are
  decoded by `deviceTreeIdleStates` and `deviceTreeThermalZones`
  (`tarwin-power/Sources/TarwinPowerFirmware`, PW-060 to PW-062), tested
  on encoded trees. Gap: nothing decodes ACPI `_LPI`, `_CST` or thermal
  objects into those values (closed at 2732, last entry of this
  section), no kernel composition calls the devicetree
  decoders with the boot tree. x64 has the MWAIT entry:
  `tarwin-arch-x64/Sources/TarwinArchX64/MonitorWait.swift`
  (`x64MonitorWait`; AX-053; `tests/MonitorWaitProbe/run.sh`, which
  needs QEMU 8.2 or later and cannot run the waits that hold the
  interrupt pending on this machine); states entered through an I/O
  port are not written. aarch64 has the entry:
  PSCI `CPU_SUSPEND` with context save and restore,
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/PSCISuspend.swift`
  (`ArmPSCIClient.enterIdle`; AA-056;
  `tests/FirmwareIdleProbe/run.sh`). rv64 has it too: SBI HSM
  `hart_suspend` with context save and restore,
  `tarwin-arch-rv64/Sources/TarwinArchRv64/HartSuspend.swift`
  (`enterRvFirmwareIdle`; AR-061; `tests/FirmwareIdleProbe/run.sh`,
  which needs QEMU 9.2 or later). Gap: no idle loop calls any of the three; the
  linked kernels still idle in `wfi` and `hlt`.
  The hosted machine does enter states: `installIdleStates`,
  `enterIdleState` and `enterSelectedIdleState` in
  `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/IdleStates.swift`
  (AH-028, `IdleStateTests`).
- Gap: no kernel composition links `TarwinPowerKernel` yet, so the power
  system calls do not run in a booted kernel. The kernel side exists
  (PW-080 to PW-085): `KernelPowerContext`
  (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/KernelPowerContext.swift`)
  is the `PowerCallContext` over the native call context and
  `KernelPowerSpace` (`.../KernelPowerSpace.swift`) owns the WakeLock
  objects, the table and the wake alarms; what remains is a composition
  whose machine conforms to `PowerCallMachine`, registers `PowerCalls`
  for 86, 87 and 134, and routes kind `wakeLock` from `destroy`,
  `lastHandleClosed` and `objectInfo`, cancelled wake operations and its
  wake-capable timer to the space. Tests:
  `tarwin-power/power-kernel/Tests/TarwinPowerKernelTests`.
  Unstated and decided: the WakeLock `Object.info` record (PW-084), the
  payload of a wake's completion (PW-085) and that a lock stops holding
  power at the kernel's next settle after its last handle closes (PW-081).
  §9.4 `Power` resource and §10.5 rule 2 (dedicated polling CPU "through
  the `Power` resource's policy"), read at 2483: authority from the
  registered resource `tarwin-power/Sources/TarwinPowerPolicy/Authority.swift`;
  polling allowances, one transition at a time, wake-source selection,
  wake-lock revocation and the per-cluster frequency ceiling
  `PowerResourcePolicy.swift`; the `RingPollingPolicy` that tarwin-ipc's
  `grantRingPolling` asks, and revoking and re-granting around a transition,
  `RingPolling.swift`. Gap: no kernel composition pins the policy or calls
  `grantRingPolling` with it, and no system call reaches it (open
  question 9).
  On the three QEMU machines the conformance guest implements
  `SuspendPlatform` (`conformance/guest/Sources/GuestCases/Power.swift`,
  hardware in `conformance/guest/Sources/GuestPlatform/Idle.swift`) and
  `conformance/check-power-guest.sh` runs the 10,000 cycles of §34.1 there:
  secondaries parked in WFI/HLT and resumed by IPI, the boot processor idle
  until its wake timer interrupt. `power.wake` (`GuestCases/PowerWake.swift`)
  wakes the same machines by a timer flagged as a wake source and by a
  wake-capable device's interrupt (PL031 via GICv3, Goldfish RTC via PLIC,
  HPET via I/O APIC), with the line enabled only while its registration is
  armed; `power.thermal` (`GuestCases/PowerThermal.swift`) runs the §26.4
  policy from zone samples to the programmed frequency ceiling and the
  service a `SchedulerHeart` gives each class.
- §26.3 ("On system suspend, the kernel asks DeviceKit to suspend devices
  in dependency order and resumes them in reverse order"), read at 2456:
  the order is planned by `planSuspend`
  (`tarwin-power/Sources/TarwinPower/PowerPlane.swift:26`, called from
  `SystemSleep.swift:45`); the runtime-idle decision of DeviceKit.md
  section 16.2 (idle delay, power assertions) is
  `tarwin-device/Sources/TarwinDeviceKit/Power.swift:29`. The kernel side
  of the request is `tarwin-power/Sources/TarwinPowerDevices`: the plane
  from the device registry (`DevicePowerPlane.swift`), one suspend or
  resume request per device with bounded waits and the measured phase
  times (`DeviceSleepDriver.swift`, `DeviceSleepRequests.swift`). Gap: no
  composition implements `DeviceManagerLink` over the manager's
  `DeviceRoot`, and no device manager reads the requests. Gap: the one
  driver with a system-sleep path, the xHCI host
  (`drivers/usb/Sources/UsbHost/Power.swift:267`), is called by no device
  manager or `SuspendPlatform`; the only callers of `suspendController`
  and `resumeController` are its own tests, and nothing applies the
  runtime-idle decision to its `suspend(slot:remoteWakeup:)`.
  DeviceKit.md section 16.3's 300 ms bound is measured by
  `DeviceSleepDriver.times` and has not run on a reference device.
- At 2516 the hosted machine suspends
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Suspend.swift`,
  AH-022): secondary CPUs parked by a maskable interrupt within a bound,
  memory self-refresh, wake-capable lines, a wake alarm, and
  `HostedSuspendHardware` (`:381`) with the hardware members of
  `SuspendPlatform`. `HostedSuspendPlatform` in
  `tarwin-power/Sources/TarwinPowerHosted` (PW-063) is the conformer over
  it, with the wake alarm and wake-capable lines signalling the wake gate,
  and `tests/TarwinPowerHostedTests` runs admission, the plane, the gate
  and the cycle runner over a multi-CPU machine. **Gap:** no hosted kernel
  composition builds it into a running kernel (its device plane is the
  test's, and nothing calls it from a `Power.setPolicy` request); the
  other conformers remain the conformance guest's two (`conformance/guest/Sources/GuestCases/Power.swift:18`,
  `PowerWake.swift:20`).
- At 5173 (PW-086 to PW-088; `ClockedSuspendTests` run here, 10 tests
  passed) the suspend path takes the kernel's timers and tells the clocks.
  `SuspendPlatform.timersOwed()`
  (`tarwin-power/Sources/TarwinPower/SuspendCycleSuite.swift`) is the
  `SystemSleepTimers` fold a platform owes a sleep, and
  `SystemSleep.admit(_:on:…)` and `runSuspendCycles` admit against it.
  `HostedClockedSuspendPlatform`
  (`tarwin-power/hosted-clocks/Sources/TarwinPowerHostedClocks/ClockedSuspendPlatform.swift`)
  is `HostedSuspendPlatform` over `HostedTimekeeper`: Boot time and the
  alarm's counter value come from the published clocks, and the boot
  CPU's idle runs inside `HostedTimekeeper.sleep`, so `Monotonic` does
  not advance over it and `Boot` does (§17.1). This closes "the suspend
  path of `tarwin-power` ... tells no clock that the system slept" and
  "builds no `SystemSleepTimers`" of the §17 entries for the hosted
  platform. **Gaps that remain:** the tables in the tests are one
  `OneShotTimers` queue and two words standing for a timer-object table,
  not `KernelTimerSpace`; the hosted kernel
  (`tessera/build/tarwin-hosted`) still constructs neither the
  timekeeper nor this platform, and the native kernel has no sleep path.
- At 5245 (PW-089, PW-090; `MachineFormTests` run here, 8 tests passed)
  the two facts §26.1 and §26.4 rule 3 hang on the kind of machine have
  a source. `MachineForm` (`tarwin-power/Sources/TarwinPower/MachineForm.swift`)
  is read by `deviceTreeMachineForm` from the root's `chassis-type` and
  by `fixedAcpiMachineForm` from the FADT's preferred profile
  (`tarwin-power/Sources/TarwinPowerFirmware/MachineForm.swift`);
  `SystemSleep.init(…form:)` offers connected standby on mobile forms and
  `ThermalZones.evaluate(now:form:)` applies skin zones on handheld ones.
  This answers "nothing derives it from the machine" and "nothing takes
  it from the machine's description" above for the decoders.
  **Gaps that remain:** no kernel composition calls either reader (the
  native kernel builds no `SystemSleep` or `ThermalZones`), the QEMU
  device trees carry no `chassis-type`, and no reference device's
  description has been read.
- Gap: no suspend or wake on a reference device. No board implements
  `SuspendPlatform`, so memory self-refresh, device power states, drain and
  wake by network pattern have not run on hardware; the emulated machines
  have a wake timer and one alarm device and no network device, so a pattern
  is matched and its arming refused there, never used to wake.
- Gap: no thermal policy on a reference device. The emulated machines have
  no temperature sensor and no frequency actuator: `power.thermal` supplies
  the temperatures and records the frequency it was told, so firmware zones,
  sensors, actuators and skin temperature have not run on hardware.
- At 2620 (landed at 2606), §26.1 (suspend-to-idle: "CPUs in their
  deepest idle state") with the Power suite of §34.1 ("10,000
  suspend-resume cycles per reference device"): the conformance guest's `power.10000-cycles` case now idles
  every processor in the state the machine's firmware gives as deepest
  (PSCI `CPU_SUSPEND` standby on aarch64, SBI `hart_suspend` on rv64
  from SBI 0.3, the processor's own wait on x64) and records each stay
  in an `IdleResidencyBook`
  (`conformance/guest/Sources/GuestCases/Power.swift:257`, `:348`,
  `:419`). It is suspend-to-idle on an emulator through the guest's own
  `SuspendPlatform`; no device is suspended by a driver and no reference
  device is involved, so the §34.1 suite is not met by it. Not run for
  this audit.
- Re-read clause by clause at 2719, each operation searched for its
  callers outside `tarwin-power` and outside tests. What follows adds to
  the entries above; nothing above was found wrong.
  - §26.1, "Tarwin does not hibernate": present by absence.
    `SystemPowerState` has the four states of the table
    (`tarwin-power/Sources/TarwinPower/PowerState.swift:3`), `SleepMode`
    the two sleeping ones (`SystemSleep.swift:3`), and no source of any
    package writes memory to storage as a resumable image ("hibernat"
    occurs once, in that file's comment). "Connected standby ... on
    mobile devices": a capability given when `SystemSleep` is built,
    false unless stated (`SystemSleep.swift:43`, refused at `:85`,
    PW-004). **Gap:** nothing derives it from the machine; outside tests
    no source names `connectedStandbySupported`. "Off": `SystemShutdown`
    (`Shutdown.swift:23`) over the same plane, reached for the `Power`
    resource holder by `TarwinPowerPolicy/PowerResourcePolicy.swift:244`.
    **Gap:** nothing calls either (open question 9), and no port's
    power-off primitive is given to it. "Devices are required to sustain
    suspend-to-idle with low drain" is a requirement on hardware with no
    figure; no drain has been measured (the package's README says so).
  - §26.2, "network packets matching registered wake patterns": the
    registration and the match exist (`WakeSources.swift:1`, `:12`,
    `activate(id:rawPacket:)` `:474`). **Gap:** no network driver and no
    source of `tarwin-net` registers a pattern, arms one in a device or
    hands a received packet to `activate`; its only callers are the
    conformance guest's (`conformance/guest/Sources/GuestCases/PowerWake.swift:538`),
    which supply the packet themselves. "`WakeLock` objects ... keep the
    system or a subsystem awake": `WakeScope` (`Wake.swift:1`), system
    admission by `preventsSystemSleep` (`:451`), one slot's by
    `preventsSleep` (`:455`). "each is attributed to its process, and the
    power service sees who holds what": `WakeHolder` (`:73`) and
    `forEachHolder` (`:425`). **Gap:** the only caller of `forEachHolder`
    is the conformance guest (`PowerWake.swift:485`); no call gives the
    list to the power service (open question 9).
  - §26.4 rule 1, "Thermal zones come from firmware tables and from
    sensor drivers": both origins are registrations of one registry
    (`ThermalZones.swift:1`, `register` `:214`, `record` `:245`).
    **Gap:** outside tests the registry is built only in the conformance
    guest (`GuestCases/PowerThermal.swift:224`), which calls its own
    zones sensor-driver zones and supplies their temperatures. DeviceKit.md
    section 14.2 has the policy consume the `Thermal` family "through the
    power service"; `Thermal` is a name in the driver API catalogue
    (`tarwin-device/Sources/TarwinDeviceKit/DriverAPICatalog.swift:36`)
    with no driver of that family under `drivers/`, and no call carries a
    zone or a sample from the power service to the registry (open
    question 9). The order of the rule is PW-001 (Fair: frequency only;
    Serious: `Background` and `Utility`; Critical: `UserInitiated`), in
    `ClusterGovernor.reserve` (`Thermal.swift:165`) and in
    `thermalThrottlePolicy` (`SchedulerPowerPolicy.swift:25`). `Default`
    work is never restricted (`.standard`, `Thermal.swift:181`): the rule
    names four of the six thread classes, see open question 18. On the
    hosted machine the zones reach the frequency pass since 2719
    (TS-123, section 12 above).
  - §26.4 rule 2, "Processes see the thermal state ... through
    LibTessera": the state is the thermal word of the power page
    (`PowerPage.swift:47`), which LibTessera reads without a call
    (`libtessera/Sources/LibTesseraNative/Power.swift:9`, `:58`).
    **Gap:** nothing publishes the kernel policy's band there. The page
    is written in two places outside tests: the conformance guest, and
    `drivers/mac-power` (`Sources/MacPowerDriver/Driver.swift:7`, `:74`),
    whose band is the Mac host's own thermal state
    (`Sources/MacPowerHost/Host.swift:24`), not a `ClusterGovernor`'s.
    16-libtessera.md has the power service publish the page (`:1842`,
    `:2403`), so the service needs the band from the kernel, and no call
    gives it (open question 9).
  - §26.4 rule 3, "Skin-temperature targets apply to handheld devices,
    including when they are docked": skin zones count when the machine
    is handheld, a handheld with no skin zone is Critical, and being
    docked is not an input, so it changes nothing
    (`ThermalZones.swift:293`, `:321`). **Gap:** `handheld` is the
    caller's argument and the only non-test caller is the conformance
    guest, which passes both values; nothing takes it from the machine's
    description.
  - §26.5: "CPU energy from the energy model and its run time per
    frequency" is `EnergyLedger.switchCPU` (`EnergyLedger.swift:206`),
    called at dispatch, at an observed frequency change and at idle, over
    `CPUEnergyModelSet` (`CPUEnergyModel.swift:82`, lookup `:120`: exact
    operating points, a frequency not in the model counted as unmodelled
    time, PW-024, PW-026). "GPU, display and radio energy reported by
    drivers" is `EnergySource` (`EnergyLedger.swift:6`) with
    `bindCounter` (`:227`) and `report` (`:246`). "The power service
    exposes it for battery usage reporting" is `sampleActiveAccounts`
    (`:299`, PW-023). **Gaps:** none of it has a caller outside the
    package's tests. No scheduler composition calls `switchCPU` (the
    dependency runs from `tarwin-power` to `tarwin-sched`, so it is the
    kernel composition's to do, and neither `tessera/build/tarwin-kernel`
    nor `tessera/build/tarwin-hosted` does); nothing fills a
    `CPUEnergyPoint` table from the device tree's energy-model properties
    or ACPI, which §12.6 rule 1 names as the model's source; no driver
    under `drivers/` reports a counter (searched for `bindCounter`,
    `EnergySource` and "microjoule"); and no call gives the accounts to
    the power service (open question 9). The conformance guest has no
    energy case, and §34.1's Power row does not ask for one.
  - DeviceKit.md section 23's milestone D5 has "1,000 suspend–resume
    cycles" as its exit test, §34.1 "10,000 suspend-resume cycles per
    reference device". They are a milestone's exit and the release's
    suite, not the same measurement, so neither was changed; the
    runner's count is the lab's (`SuspendCyclePlan`).
- At 2732 (PW-064 to PW-068), §26.1 and §26.4 rule 1 ("Thermal zones
  come from firmware tables"): ACPI is decoded. The product
  `TarwinPowerACPI` reads, from the namespace `tarwin-device`'s
  interpreter holds, each CPU's `_LPI` (flattened with its processor
  containers' as platform-coordinated entry) or `_CST` into the tables
  the devicetree decoder fills (`acpiIdleStates`,
  `tarwin-power/Sources/TarwinPowerACPI/AcpiIdleStates.swift:107`), every
  `ThermalZone` with its `_CRT`, `_HOT`, `_PSV` and `_ACx` trips and its
  `_TZP` period (`acpiThermalZones`, `AcpiThermalZones.swift:38`), and a
  zone's `_TMP` (`acpiThermalTemperature`, `:98`). A read is refused
  whole rather than taken in part (PW-067). Tests
  `tests/TarwinPowerACPITests` over definition blocks compiled by `iasl`
  (`tests/AcpiFixtures`); `check-acpi-profile.sh` builds it as Embedded
  Swift for the three instruction sets. Not run for this audit.
  **Gaps:** the three functions are called only by the tests and by
  `profile/AcpiProfile.swift`; no kernel composition reads the machine's
  namespace with them, registers the zones or samples `_TMP` on the
  zone's period, as none calls the devicetree decoders. Cooling-device
  lists (`_PSL`, `_ALx`), `_TC1`, `_TC2`, `_TSP` and `_SCP` are not read
  (PW-068), so a fan is not driven from an ACPI zone; §26.4 names no
  cooling device, DeviceKit.md section 14.2 gives fans to `Thermal`
  drivers. The x64 MWAIT and rv64 SBI entries the decoded states name
  are written in the ports since 3012 and this request (AR-061, AX-053;
  first entry of this section); nothing passes a decoded state to them.

- §26.5 at 3717 (PW-072 to PW-079): the energy model is read from
  firmware, closing "nothing fills a `CPUEnergyPoint` table" in the gap
  above. From the devicetree `deviceTreeOperatingPoints`
  (`tarwin-power/Sources/TarwinPowerFirmware/DeviceTreeOperatingPoints.swift:114`)
  reads the `operating-points-v2` tables; on ACPI `acpiPerformanceStates`
  (`tarwin-power/Sources/TarwinPowerACPI/AcpiPerformanceStates.swift:194`)
  reads each processor's `_PSS` into the tables `CPUEnergyModelSet`
  takes, with its `_PCT` registers, `_PSD` domain and `_CPC` (revisions
  1 to 3), and `acpiPerformanceLimit` (`:334`) evaluates `_PPC`. A state
  without stated power is left out of the model, and a malformed object
  refuses the read whole (PW-079). Tests `AcpiPerformanceStateTests`
  over `tests/AcpiFixtures/perf.asl` and `perf-defects.asl`, run for
  this entry, as was `check-acpi-profile.sh`. **Gaps:** both decoders
  are called only by tests and the profiles; no kernel composition
  builds the model from the boot tables or calls `switchCPU`, and no
  port programs the `_PCT` or CPPC registers or re-reads `_PPC` on its
  notification. A processor with `_CPC` alone has no energy model, as
  CPPC states no power. The `_PSS` fixtures are written for the tests,
  not taken from a machine.

- §26.4, §26.5 at 2901 (AH-031, AH-043, folded at 2904, not read
  clause by clause): the hosted machine models cluster operating
  points, a per-cluster energy meter and thermal zones heated by what
  the CPUs draw
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/OperatingPoints.swift`,
  `Thermal.swift`). It is a model for host tests: it gives the thermal
  governor and the energy report something to run against and changes
  no finding about a target, where no sensor or meter driver is
  composed.
- §26.5, §12.7 folded at 3028 (PW-072 to PW-075, the change of 2966;
  read, not run). A decoder of the device tree's operating points and
  idle states exists: `deviceTreeOperatingPoints` and
  `deviceTreeSchedulerPowerStates`
  (`tarwin-power/Sources/TarwinPowerFirmware/DeviceTreeOperatingPoints.swift`)
  give §12.7's energy model its per-cluster points from
  `operating-points-v2` and the capacity and power properties. **Gap
  that stands:** their only caller outside the tests is the kernel
  profile compile check (`tarwin-power/profile/FirmwareProfile.swift:45`,
  `:55`); no composition fills a `CPUEnergyModelSet` from firmware, and
  on ACPI (`_CPC`, `_PSD`) nothing decodes the same data.
- Folded at 5609 (PW-091 to PW-094, the change of 5602; read, tests not
  run), §26.1 with §12.7 rule 2 ("The idle governor chooses CPU idle
  states"): what the governor chose can now be entered.
  `CPUIdleStateSet.enterIdle`
  (`tarwin-power/Sources/TarwinPower/IdleEntryPath.swift:143`) enters
  the chosen state over an `IdleEntryPort` (`:22`), waits in the
  architectural state in the same pass when the port refuses or
  firmware rejects the state, and withdraws a rejected state for that
  CPU (`IdleStateWithdrawals`, `:34`, at most 64 states per CPU). The
  ports are a nested package, `tarwin-power/power-ports`
  (`TarwinPowerPorts`): `ArmIdlePort` (WFI and PSCI `CPU_SUSPEND`),
  `RvIdlePort` (WFI and SBI `hart_suspend`) and `X64IdlePort`
  (MONITOR and MWAIT). **Gaps:**
  - No source outside `tarwin-power` names `enterIdle`,
    `IdleEntryPort` or `TarwinPowerPorts`: the linked kernel's idle
    thread does not call it and `build-kernel.sh` does not list the
    module, so no processor of a linked kernel enters a state deeper
    than its architectural wait.
  - x64 (PW-094): a `_CST` state entered by reading a
    processor-control I/O port is not admitted, and a CPU without
    MONITOR and MWAIT gets no port at all, so it has no idle entry
    from this package. §26.1 does not exempt such a CPU; §5.1's x64
    row does not require MONITOR and MWAIT.
    (Closed in the package at 6440, PW-095 and PW-096; last entry of
    this section.)
  - The four decisions are in `tarwin-power/decisions.md` and not in
    `docs/decisions.md` (§1.4 rule 1; section 38).
- **Section re-read at 6370** (last at 2719), clause by clause, caller
  by caller; read, tests not run. Every operation named below was
  searched for outside `tarwin-power` and outside tests and benchmarks.
  No gap of the entries above is closed; the status stays Mechanism.
  - **What changed since 2719.** `tarwin-power/Sources/TarwinPower` is
    in the linked kernel's module list
    (`tessera/build/tarwin-kernel/build-kernel.sh:153`), so the module
    is compiled for the kernel profile and linked. No source of the
    composition (`tessera/build/tarwin-kernel/Sources/TarwinKernel`)
    imports it: the kernel that boots names no type of this section.
    `TarwinPowerPorts`, `TarwinPowerKernel` and `TarwinPowerPolicy`
    are named outside the package only by the host-suite registry
    (`conformance/Sources/HostSuites/Registry.swift`).
  - §26.1 ("Suspend-to-idle … CPUs in their deepest idle state,
    devices in low-power states, memory in self-refresh, wake on
    configured interrupts"). `SuspendPlatform` has two kinds of
    conformer: the conformance guest
    (`conformance/guest/Sources/GuestCases/Power.swift`,
    `PowerWake.swift`) and the hosted machine
    (`tarwin-arch-hosted/.../Suspend.swift`). `planSuspend`,
    `KernelPowerSpace`, `KernelPowerContext` and `PowerCallMachine`
    have no caller outside the package. **Gap, new observation:** no
    source issues PSCI `SYSTEM_SUSPEND` (only the function identifiers
    are declared,
    `tarwin-arch-aarch64/Sources/TarwinArchAarch64/PSCIStart.swift:39`–`:40`),
    no x64 source enters S0ix or programs a platform's low-power idle,
    and memory self-refresh exists only in the hosted machine and as
    `prepareMemorySelfRefresh` of the conformance guest. "Connected
    standby … on mobile devices": `connectedStandbySupported` has no
    reader outside the package. "Tarwin does not hibernate": no source
    writes memory to storage for a power state; conformant by absence.
  - §26.2 ("interrupts from devices DeviceKit marks wake-capable,
    timers flagged as wake sources, and network packets matching
    registered wake patterns"). Timers: the kernel timer space carries
    the flag and the entitlement (`wakeEntitled`,
    `tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingObjects.swift:146`;
    `systemSlept(for:)`, `KernelTimerSpace.swift:303`), and neither has
    a caller in a kernel composition (section 17). Devices: the USB
    host driver suspends its controller with a wake policy
    (`drivers/usb/Sources/UsbHostDriver/Driver.swift:385`,
    `drivers/usb/Sources/UsbHost/Power.swift:272`), which is the one
    driver-side wake arming under `drivers/`. **Gap, new observation:**
    `registerPattern` and `WakePattern` are named outside the package
    only by the conformance guest (`GuestCases/PowerWake.swift`); no
    source of `drivers/usb-net`, `drivers/virtio`, `tarwin-net` or
    `tarwin-device` carries a wake pattern to a network device, so
    "network packets matching registered wake patterns" stops at the
    registry. `WakeLock` ("each is attributed to its process, and the
    power service sees who holds what"): `forEachHolder` and
    `activate(id:` are called outside the package only by the
    conformance guest; no power service exists to see them
    (`grantRingPolling` is still only defined, in
    `tarwin-ipc/Sources/TarwinIPCObservers/RingPolling.swift`).
  - §26.3 ("the kernel asks DeviceKit to suspend devices in dependency
    order and resumes them in reverse order"). `SystemShutdown`,
    `DeviceManagerLink` and `DevicePowerPlane` have one new user
    outside the package and the conformance guest:
    `tarwin-update/Sources/TarwinUpdateDevices/DeviceQuiesce.swift`
    (the soft reboot's quiesce, section 29). The suspend path itself
    is still driven only by the conformance guest and the hosted
    machine.
  - §26.4 rule 1 ("Thermal zones come from firmware tables and from
    sensor drivers. The kernel's thermal policy caps cluster
    frequencies, then restricts `Background` and `Utility` work, then
    caps `UserInitiated`"). `acpiThermalZones`,
    `acpiThermalTemperature` and `deviceTreeThermalZones` have no
    caller outside the package. A driver of the Thermal family now
    exists, `drivers/acpi-thermal` (section 19), which supersedes "no
    driver of that family under `drivers/`" above; it imports nothing
    of `TarwinPower`, and no path carries a zone reading from a driver
    host to the kernel's registry. **Gap, narrowed:** the first
    step of the order has an actuator that no composition builds.
    `SchedulerFrequencyHardware`
    (`tarwin-sched/Sources/TarwinSched/FrequencyControl.swift:12`) now
    has a target conformer, `ClusterFrequencyActuator`
    (`tarwin-power/Sources/TarwinPower/FrequencyActuator.swift`), over
    `X64PerformancePort` and `RvPerformancePort`
    (`tarwin-power/power-ports/Sources/TarwinPowerPorts/Performance.swift`)
    and `MappedPerformancePort`
    (`tarwin-power/Sources/TarwinPower/PerformanceRegister.swift`;
    decisions PW-097 to PW-100). It has no caller outside the package,
    neither port has written a register on a machine, and registers in
    a platform communication channel, `_PCT` I/O ports and SCMI message
    transports are not driven. `acpiPerformanceStates`,
    `acpiPerformanceLimit` and `deviceTreeOperatingPoints` have no
    caller outside the package. `ClusterGovernor` is used outside it
    by the conformance guest and by
    `tarwin-sched/hosted/Sources/TarwinSchedHosted/ThermalFrequency.swift`.
  - §26.4 rule 2 ("Processes see the thermal state (`Nominal`, `Fair`,
    `Serious`, `Critical`) through LibTessera"). The four names agree:
    `ThermalLevel` (`tarwin-power/Sources/TarwinPower/Thermal.swift:2`–`:5`)
    and LibTessera's reader, which accepts `thermalLevel <= 3`
    (`libtessera/Sources/LibTesseraNative/Power.swift:9`, `:33`). The
    `PowerPage` it reads is written outside the package by the
    conformance guest and by `drivers/mac-power`; no kernel
    composition maps it into a process.
  - §26.4 rule 3 ("Skin-temperature targets apply to handheld
    devices, including when they are docked and driving a display").
    `handheld` and the chassis kind are named outside the package only
    by the conformance guest (`GuestCases/PowerThermal.swift`); no
    firmware decoder or DeviceKit source sets a machine's chassis.
  - §26.5 ("CPU energy from the energy model and its run time per
    frequency, plus GPU, display and radio energy reported by
    drivers. The power service exposes it"). `switchCPU`,
    `bindCounter`, `sampleActiveAccounts`, `CPUEnergyModelSet` and
    `EnergySource` have no caller outside the package: the scheduler's
    context switch does not account run time per frequency, no driver
    reports a component's energy, and there is no power service.
  - Decisions. `tarwin-power/decisions.md` has 100 rows (PW-001 to
    PW-100) and `docs/decisions.md` has all of them (§1.4 rule 1;
    section 38).
- Folded at 6511 (PW-095 and PW-096, the change of 6440; read,
  `tests/HaltIdleProbe/run.sh` run here on QEMU 6.2: "passed emulated
  and under hardware virtualization"; the package's host tests not
  run), §26.1. The x64 gap of the entry folded at 5609 is closed in
  the package:
  - A CPU without usable MONITOR and MWAIT has `X64HaltIdlePort`
    (`tarwin-power/power-ports/Sources/TarwinPowerPorts/X64.swift:278`):
    its architectural wait is `sti; hlt; cli` in the package's own
    assembly (`Sources/TarwinPowerPortsX64Asm/Idle.S`), and its wake is
    `X64IdleInterruptWake` (`X64.swift:101`; `x64InterruptWait`,
    `:164`), two atomic words with which a waker sends an interrupt
    only to a CPU that marked itself waiting (PW-095).
  - Both x64 ports admit a `_CST` state entered by a processor-control
    port read when the board gives them an `X64PortReadIdle`
    (`:81`; `x64IdleAdmits` `:32`, `x64HaltIdleAdmits` `:48`); port
    zero is never admitted, and a board is to make the value only for
    a processor that needs neither bus-master arbitration turned off
    nor a cache flush in those states (PW-096).
  - **Gaps that stand.** No source outside `tarwin-power` constructs
    `X64HaltIdlePort`, `X64PortReadIdle` or `X64IdleInterruptWake`
    (searched in `tarwin-arch-x64`, `tarwin-sched`, the conformance
    guest and `tessera/build/tarwin-kernel`), and
    `build-kernel.sh` still lists `tarwin-power/Sources/TarwinPower`
    (`:153`) and not `TarwinPowerPorts`: the first gap of the 5609
    entry is unchanged, and the linked x64 kernel's idle thread still
    waits with `tarwin-arch-x64`'s own halt. A `_CST` C3 that needs
    `ARB_DIS` or a cache flush stays withdrawn on every board (PW-096
    says why: an `IdleEntry` carries a port and no C type). The probe
    is not in the host-suite registry (section 34).
  - Decisions. `tarwin-power/decisions.md` now has 96 rows (PW-001 to
    PW-096); PW-049 to PW-096 are only in the package file.

- Folded at 7069 (AX-056, the change of 6763; read, the probe not run
  here), §12.7 rule 2 ("The idle governor chooses CPU idle states")
  and §26.1, with §18.4 and §25.8. `tarwin-arch-x64` now has the two
  x64 idle entries that need no wake word, beside the MONITOR and
  MWAIT of AX-053:
  - `x64HaltWait(clearBuffers:)`
    (`tarwin-arch-x64/Sources/TarwinArchX64/IdleWait.swift:70`): STI
    directly before HLT, CLI after, so an interrupt pending at the
    call ends the halt; `x64PortWait(_:clearBuffers:)` (`:90`) enters
    an ACPI state by a byte read of its system I/O port
    (`X64PortIdleState`, `:12`) with interrupts masked. Both are
    refused with interrupts unmasked, and `clearBuffers` executes VERW
    last (§25.8). System I/O ports are `x64PortRead8/16/32` and
    `x64PortWrite8/16/32` (`PortIO.swift:27` to `:62`;
    `x64PortAccessValid`, `:73`).
  - Two changes to the exception path, which bear on §18.4
    ("Exception entry saves the interrupted context ... and
    dispatches"): a trap delivered exactly on the HLT or MWAIT of a
    wait resumes past it, and a return to a kernel address other than
    the interrupted one rewrites the supervisor shadow stack's copy
    with WRSS. AX-056 states what was executed nowhere: a port read
    that stops a CPU, and the shadow-stack rewrite (no emulator here
    has CET shadow stacks); `tests/check-entry-assembly.sh` checks
    only that the instructions are in the exit.
  - The probe is registered: `probe.x64.idle-wait`, suite `power`
    (`conformance/Sources/HostSuites/Registry.swift:1081`).
  - **Gaps that stand.** No source outside `tarwin-arch-x64` names
    `x64HaltWait`, `x64PortWait`, `X64PortIdleState` or the port
    accessors (searched in every package's sources, the conformance
    guest and `tessera/build/tarwin-kernel`). So there are now two
    implementations of the same x64 idle, this one and
    `tarwin-power/power-ports`' `X64HaltIdlePort` and
    `X64PortReadIdle` of PW-095 and PW-096 (the entry folded at 6511
    above), each with its own assembly, and neither is called by a
    governor or by the linked kernel; `build-kernel.sh` lists
    `tarwin-power/Sources/TarwinPower` and not `TarwinPowerPorts`.
    Which of the two the x64 idle thread uses is for their owners to
    decide before one is linked; §12.7 and §26.1 name no entry
    mechanism, so the specification is not what decides it.

- Folded at 7266 (PW-101 to PW-104, the change of 7088; read,
  `EnergyRunBookTests` and `EnergyAccountingMachineTests` run here: 9
  tests passed), §26.5 ("CPU energy from the energy model and its run
  time per frequency") with §12.5. The package now has the form the
  dispatch path of a kernel with more than one CPU can use:
  - `EnergyRunBook`
    (`tarwin-power/Sources/TarwinPower/EnergyRunBook.swift:23`): one
    cache-line slot a CPU and one cell a process, added to atomically
    at each boundary (`switchCPU` `:99`, `frequencyChanged` `:150`,
    `settle` `:166`), so a switch takes no lock shared with another
    CPU (PW-101). A ledger made over a book
    (`EnergyLedger.swift:133`) moves a cell into its account when the
    account is sampled or closed; a sample holds what each CPU added
    up to its last boundary (PW-102), and a close while a CPU runs
    for the account is refused (PW-103).
  - `EnergyAccountingMachine`
    (`EnergyAccountingMachine.swift:35`) wraps a CPU's
    `SchedulerMachine` and makes the scheduler's accounting hooks the
    boundaries (`endCPUAccounting` `:84`, `beginCPUAccounting` `:93`),
    charging the process of the *charging* thread, which is §12.5's
    donated service billed to the caller (PW-104); its inputs are an
    `EnergyDispatchBinding` (`:4`: the clock, a thread's account, the
    CPU's frequency).
  - `check-energy-profile.sh:23` compiles `EnergyRunBook.swift` in
    the kernel profile for the three targets (not run here).
  - **Gaps that stand.** No source outside `tarwin-power` and its
    tests names `EnergyRunBook`, `EnergyAccountingMachine` or
    `EnergyDispatchBinding` (searched in every package's sources, the
    conformance guest and `tessera/build/tarwin-kernel`): no
    composition wraps a scheduler machine, so the §26.5 gap of the
    entry above ("the scheduler's context switch does not account run
    time per frequency") is narrowed to its caller. No conformer of
    the binding exists outside the tests, no driver reports a
    component's energy, and there is no power service. The serialized
    `EnergyLedger.switchCPU` is called outside the package only by
    `conformance/tests/PowerConformanceTests/Power.swift`.
  - Decisions. `tarwin-power/decisions.md` has 104 rows (PW-001 to
    PW-104) and `docs/decisions.md` has all of them.

- Folded at 8116 (AH-062, the change of 8109; read, tests run). §12.7
  item 1 ("Frequency is chosen per cluster by the scheduler ... and
  capped by thermal policy (section 26.4)") and §26.4 rule 1 ("The
  kernel's thermal policy caps cluster frequencies") have, on the hosted
  machine, the registers a kernel writes:
  `HostedMachine.installPerformanceControls`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PerformanceRequests.swift:173`)
  gives clusters request registers under one of the two coordinations
  of `tarwin-power`'s `FrequencyCoordination`, and
  `HostedPerformanceRequestHardware` (`:335`) is the hardware side a
  kernel is given; `setPerformanceRequestsRefused` (`:302`) is the
  test's fault. Tests `PerformanceRequestTests.swift` and a benchmark in
  `Benchmarks.swift`, run here (see the header).
  **Gap that stands:** this is the test machine's half. Nothing outside
  `tarwin-arch-hosted` calls `installPerformanceControls`: no scheduler
  or thermal policy of a linked kernel writes a request through it, and
  no bare-metal architecture package writes a real performance register
  from the scheduler's choice.

### §27 Probes — Partial

- §27.2: budget `tarwin-probe/compiler/Sources/ProbeAnalysis/Analyze.swift:139`.
  §27.3: hook kinds `tarwin-probe/Sources/TarwinProbe/Profile.swift:24`.
  §27.4: device-key probe role
  `tarwin-probe/Sources/TarwinProbeSecurity/SignatureVerification.swift:78`.
  §27.3 hook sites: `tarwin-probe/Sources/TarwinProbe/HookPoint.swift`
  (`ProbeHookPoint.hit`, `filterPacket`, `filterEndpoint`, `ProbeHookDirectory`),
  typed contexts `HookContext.swift`; §27.4 rule 3 publish and drain through a
  point `HookAttach.swift`.
- §27.1/§27.2 front end: `tarwin-probe/compiler/Sources/ProbeFrontend`
  (`lowerProbeModule`, `verifyProbeModule` in `Lower.swift`) reads the module
  `swiftc -emit-ir` prints for a probe compiled with
  `tarwin-probe/compiler/kit/ProbeKit.swift` (`Compile.swift` gives the
  arguments) and lowers what `tarwin_probe_entry` reaches to the term graph
  `worstCase` checks: loop bounds and value ranges `Ranges.swift`, control
  flow `Flow.swift`, PR-035 to PR-038. Tests run on compiler output for all
  three architectures (`compiler/tests/ProbeFrontendTests`).
- §27.4 rule 1 linking and §27.2 rule 4 helpers: `linkProbeObject`
  (`tarwin-probe/compiler/Sources/ProbeLink/Link.swift`, PR-040) links the
  compiler's object for all three architectures into the relocation-free
  text of the canonical image: entry veneer with the landing pad, helper
  stubs through the helper vector (`ProbeHelperVector`, PR-039), only what
  the entry reaches. The kernel side is
  `tarwin-probe/Sources/TarwinProbe/Helpers.swift` (`ProbeHelperFrame`, the
  seven helpers over the pinned maps, `ProbeMapLock`, `probeKeyedHash`,
  `ProbeHelperFrames.run`, PR-041) and the entry symbols
  `Sources/TarwinProbeEntries/Entries.swift`. `compiler/tests/ProbeLinkTests`
  compiles the fixture probes, links them and, on an x64 host, maps the text
  below a filled vector and runs it against real maps.
  **Gap:** no architecture port maps the vector, defines
  `tarwin_probe_current_frame` or consults `ProbeImageExtents` (PR-042) in
  its trap handler yet, so a trap inside a probe image is not turned into a
  failed hit on a booted kernel. The installed compiler emits no
  return-address signing or shadow-stack instructions for the freestanding
  targets, so inside a probe only the entry's landing pad is hardened.
- Scheduler events: `tarwin-sched` raises every committed switch, wake-up
  and migration through `SchedulerMachine.schedulerEvent`
  (`tarwin-sched/Sources/TarwinSched/SchedulerEvents.swift:11`, TS-100); the
  cases map one-to-one onto `ProbeSchedulerEvent`.
  `KernelObserver.schedulerEvent`
  (`tarwin-trace/observe/Sources/TarwinObserveSites/Sites.swift`) forwards
  them to the scheduler hook point and the reporting CPU's trace ring.
- Block and file events: `tarwin-block` raises every request that reached a
  driver and every accepted completion as a `BlockEvent`
  (`tarwin-block/Sources/TarwinBlock/Queue.swift`, `PortBlockQueue.swift`),
  and `trfs` raises file-system server requests and completions as an
  `FsEvent` (`trfs/Sources/TRFS/FsRingSession.swift`) and carries a kernel
  volume's block events through `TrfsBlockLink.observe` (ST-046). The fields
  are those of `ProbeContext.block` and `ProbeContext.file`. `KernelObserver.blockEvent` and `fileEvent` (same file) forward them to
  the block and file hook points, and block events to the trace ring.
- Observation points: `KernelObserver`
  (`tarwin-trace/observe/Sources/TarwinObserve/Observer.swift`, OB-039) owns
  the hook directory and the trace rings, registers the six kernel-wide
  points and has one report function per §27.3 hook and §28.2 event.
  System calls: `dispatchCall` and the three architecture entries
  (`tarwin-syscall/Sources/TarwinSyscall/Dispatch.swift`, EX-132) report
  entry and exit to a `CallObserver`; `KernelCallObserver`
  (`TarwinObserveSites/Sites.swift`, OB-042) forwards them to the calling
  CPU's trace ring and the system-call hook points.
  Page faults (from `PageFault`), interrupts (a bracket around the handler),
  fence signals (from a signal's `FenceReply`) and the three audit events
  (from `HandleMutation`/`MoveInstallResult`, `KernelEntitlements` and a
  created process's KOID) have adapters in
  `TarwinObserveSites/KernelPathSites.swift` (OB-060); the network trace is
  a tap behind the worker's packet filters, `NetWorker.attachNetworkTrace`
  (`TarwinObserveNet/NetworkFilters.swift`, OB-061). Tests:
  `tarwin-trace/observe/tests/TarwinObserveSitesTests/KernelPathSites.swift`,
  `tests/TarwinObserveNetTests/NetworkTrace.swift`.
  **Gap:** no booted kernel image constructs it yet, so no trap handler,
  fence call, handle-table caller, entitlement check or process creation
  calls these adapters.
- Network filters: `tarwin-net/Sources/TarwinNet/PacketFilter.swift`
  (packet filter, NET-026) and `EndpointFilter.swift` (endpoint filter,
  NET-034) take a handler per hook token; `NetWorker.attachPacketProbe` and
  `attachEndpointProbe`
  (`tarwin-trace/observe/Sources/TarwinObserveNet/NetworkFilters.swift`,
  OB-043) install the armed hook point's `filterPacket`/`filterEndpoint`
  there, and the probe's packet helper reads the worker's packet through
  `ProbePacket` (`tarwin-probe/Sources/TarwinProbe/Helpers.swift`, PR-043).
  Tests: `tarwin-trace/observe/tests/TarwinObserveNetTests/NetworkFilters.swift`.
  **Gap:** no booted kernel image registers the points and calls the attach
  functions when a probe is armed.
- **Gap:** the callers of `tarwin-object`'s handle table and of
  `tarwin-security`'s entitlement masks do not hold an observer, so §27.3's
  security audit hook does not fire in a kernel path; the adapters they
  call are `auditHandleCreation`, `auditEntitlementCheck` and
  `auditProcessCreation` (OB-060).
- Re-read clause by clause at 2645. The entries above stand (the
  searches were repeated: `tarwin_probe_current_frame` is declared only
  at `tarwin-probe/Sources/TarwinProbeEntries/Entries.swift:10`, and
  `ProbeImageExtents` is used only by the package and the fuzz target).
  Added:
  - §27.3, rows "Tracepoint", "Function entry and exit" and "Security
    audit": the report functions are `KernelObserver.tracepoint`,
    `functionEntry`, `functionExit` and `audit`
    (`tarwin-trace/observe/Sources/TarwinObserve/Observer.swift:375`,
    `:384`, `:395`, `:364`). **Gap:** none has a caller outside tests, the
    fuzz target and the conformance guest. No kernel package declares a
    tracepoint, and nothing makes "an exported kernel function" a hook
    site: there is no list of exported functions, no compiled-in site and
    no patching of an entry (terms searched outside tests:
    `.tracepoint(cpu`, `.functionEntry(cpu`, `.functionExit(cpu`,
    `.audit(cpu`).
  - §27.2 rule 3 ("created as kernel objects with fixed capacities"):
    the four kinds are `ProbeMapKind`
    (`tarwin-probe/Sources/TarwinProbe/Profile.swift:49`), their owners
    `ElementMap.swift`, `HashMap.swift` and `RingMap.swift`, sized by one
    plan (PR-015). **Gap:** the specification defines no call that creates
    a probe map and the call table has one probe call, `probeAttach`
    (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:146`); the
    maps reach `attachSignedProbeImage` through its `attachmentMap`
    closure, which only tests, the fuzz target and the guest supply.
  - §27.4 rule 1 ("The compile service verifies ... compiles ... and
    signs it with the device key in the probe role"): verification,
    compilation, linking and signing are the host libraries of
    `tarwin-probe/compiler` (`ProbeAnalysis/CompileSign.swift:64`,
    `Sign.swift:17`, `signProbeDeviceImage`). There is no compile service
    on a device and no device key behind the signer outside tests.
  - §27.4 rule 2 ("Attaching a probe requires the `Probe` resource ...
    and a signed probe whose declared hook and maps match the
    attachment"): `attachSignedProbeImage`
    (`tarwin-probe/Sources/TarwinProbe/ObjectAuthority.swift:31`) checks
    the registered `Probe` resource object (`resources.authorizes(resource,
    kind: .probe)`, `:44`) before it parses anything, then the manifest's
    hook identifier and maps (`Native.swift:43`, PR-010). **Gap:** no
    system-call provider dispatches call 65544: outside `tarwin-probe`
    the only sources that name `probeAttach` are the number tables of
    `tarwin-syscall` and LibTessera's backend, so no process can attach a
    probe to any kernel. Open question 15 is about which resource a packet
    filter needs.
  - §27.4 rule 3 ("≤ 50 ns per hook hit on reference devices"): not
    measured on any device; the conformance guest has no overhead case
    (§34), and the host figures of `tests/TarwinProbeTests/HelperScaleBenchmarks.swift`
    are of helpers, not of a hook hit on a target.
- Folded at 3525 (PR-044 and PR-045, the change of 3086; read, not
  run: `tests/NativeHitProbe/run.sh` needs QEMU for the three ISAs and
  was not started). Three things §27 needed and did not have:
  - §27.4 rule 1 ("under the kernel profile's code model and
    hardening"), and on whose stack a probe runs: a
    probe's machine code obeys a code model (no red zone, no
    floating-point or vector register), which the compile path enforces
    twice, by the flags it gives the compiler and by refusing
    (`codeModel`, `tarwin-probe/compiler/Sources/ProbeFrontend/Lower.swift:279`)
    any reachable function whose attributes do not state it. The
    specification says nothing of a probe's use of the interrupted
    stack or of vector state; PR-044 records the rule.
  - A probe that traps (the specification has no rule for it: §27.2
    rule 1 has "Defined semantics only", and Swift's own run-time checks
    end in a trap; PR-038, PR-042: such a hit is a failed hit): the
    dispatcher enters an image
    through `tarwin_probe_enter`
    (`tarwin-probe/Sources/TarwinProbeEntryAsm/Enter.S`), which records
    the callee-saved registers, and a trap inside a recorded image
    extent is answered by `probeTrapResume`
    (`Sources/TarwinProbeEntries/Entries.swift:128`), which unwinds that
    hit alone.
  - §27.4 rule 1: `tarwin-probe-build`
    (`compiler/Sources/tarwin-probe-build`, `ProbeBuild/Build.swift`)
    compiles, verifies and links a probe source into an image on the
    host, and `tests/NativeHitProbe` runs such images natively on QEMU
    for aarch64, x64 and rv64, as its README states, with a bare image
    playing the kernel.
  **Gaps that stand:** no architecture port's trap handler calls
  `probeTrapResume` (the only callers are that probe's own vectors;
  searched in the sources of the three `tarwin-arch-*` packages and of
  `tessera/build/tarwin-kernel`), and `TarwinProbeEntries` with its
  assembly is not in the kernel's module list, so in the linked kernel
  a probe that trapped would be a kernel fault and a panic (§30.1).
  The trampoline's shadow-stack paths (GCS, CET, Zicfiss) have not run
  (the probe's README, "Not covered here"). `tarwin-probe-build` does
  not sign: the compile service on a device and its device key are
  absent as before, and call 65544 still has no provider. §27.4 rule
  3's 50 ns is still unmeasured on a target; the native probe checks
  results, not time.
- PR-046 (the dispatcher): what a composition needs between a hook
  point's `enter` and a pinned image is now one type,
  `ProbeDispatcher` (`tarwin-probe/Sources/TarwinProbeEntries/Dispatcher.swift`).
  The image word is the address of a `ProbeLoadedImage` (entry, text
  extent, hook family, pinned maps); `enter(image:cpu:context:packet:)`
  builds the helper frame from it and enters through the trampoline,
  `currentFrame(cpu:)` is what `tarwin_probe_current_frame` returns, and
  `trapResume(programCounter:cpu:)` answers the trap handler from the
  image the CPU's current hit entered, with no table of attached images.
  Evidence, on an x64 Linux host with the process as the kernel
  (`compiler/tests/ProbeLinkTests/Dispatcher.swift`): the compiled
  tracing probe and packet filter entered for a tracepoint record and a
  packet context, a context of another hook family refused before the
  image runs, traps inside the running image, in a hit that interrupted
  another and in other text, and the cost of a hit at 4 and 200,000
  attached images. **Gaps that stand:** no architecture port and no
  kernel composition constructs it (it has run on no target; the three
  callers above are that test file's), `tests/NativeHitProbe` still
  enters images by hand over `ProbeImageExtents`, and nothing builds a
  `ProbeLoadedImage` from an attach call, since call 65544 has no
  provider.

- Re-read clause by clause, caller by caller, at 3633. No gap closed
  and none was found. The searches of the
  entries above were repeated in the sources of every package and of
  `tessera/build`, outside tests, the fuzz targets, the probes and the
  conformance guest: `probeTrapResume`, `tarwin_probe_current_frame`,
  `ProbeImageExtents`, `attachSignedProbeImage` and
  `signProbeDeviceImage` are named only inside `tarwin-probe`;
  `KernelObserver` and `ProbeHookDirectory` are constructed by nothing;
  the report functions for tracepoints, function entry and exit and
  audit, the three audit adapters and the three network attach
  functions have no caller; `probeAttach` is named outside the package
  only by the number tables
  (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:146`,
  `conformance/Sources/Acceptance/SyscallCalls.swift:153`). The kernel
  image build lists `TarwinProbe` and `TarwinProbeSecurity`
  (`tessera/build/tarwin-kernel/build-kernel.sh:127`, `:128`) and not
  `TarwinProbeEntries`, and no source of the kernel composition
  imports either, so the link keeps none of it. Confirmed present, by
  clause: §27.2 rule 1's four refusals and rule 2's "No recursion" are
  `assembly`, `targetIntrinsic`, `rawPointerConversion`,
  `unmanagedInstruction`, `indirectCall` and `recursion`
  (`tarwin-probe/compiler/Sources/ProbeFrontend/Lower.swift:17`, `:18`,
  refused at `:468`, `:538`, `:545`, `:548`, `:573`); rule 2's count
  and §32's map capacity are `Profile.swift:6` and `:8`; §27.3's eight
  rows are the eleven hook kinds of `Profile.swift:26` to `:36` (entry
  and exit, and system-call entry and exit, are two kinds each, and
  block and file events are two).

- Folded at 6700 (PR-047, the change of 6642; read; the run of
  `conformance/check-probes-guest.sh` started here is recorded at the
  end of this entry), §27.2, §27.3 and §34.1. The conformance guest
  now enters compiled probes on the three targets
  (`conformance/guest/Sources/GuestCases/ProbesNative.swift`, ten
  cases at `:1453` to `:1465`: `probes.maps-and-rings`,
  `probes.helper-isolation` and one `probes.hook.*` for each of the
  eight rows of §27.3). Its `build.sh` builds `tarwin-probe-build` for
  the host and has it compile, verify and link five probes of the
  guest's own (`conformance/guest/probes/`) for the machine's
  architecture; a case copies a text below a helper vector page and
  the kernel's dispatcher enters it through the entry trampoline, the
  image answering `tarwin_probe_current_frame`
  (`conformance/guest/Sources/GuestMain/ProbePort.swift:6`).
  - Closed in part, the PR-046 entry above ("no architecture port and
    no kernel composition constructs it (it has run on no target")):
    `ProbeDispatcher` is constructed on target by the guest
    (`ProbesNative.swift:250`, `:251`), with `TarwinProbeEntries` in
    the guest's module list (`conformance/guest/build.sh:92`). It is
    still constructed by no kernel: outside the package and its tests
    the guest is its only user, and `TarwinProbeEntries` is still
    absent from `tessera/build/tarwin-kernel/build-kernel.sh`.
  - **Gaps that stand,** stated by the guest's README
    (`conformance/guest/README.md:319` to `:324`) and by PR-047: the
    instruction meter of §27.2 rule 2 is the case's counter (the guest
    has no retired-instruction meter); no hook site of a running
    kernel calls a hook point (§27.3); no trap is taken inside an
    image on these machines (trap recovery runs in
    `tarwin-probe/tests/NativeHitProbe` only); native hits are entered
    on the boot processor acting as each kernel CPU in turn; no signed
    artifact is loaded, so §27.1 ("signed with the device key") and
    the attach call (65544, no provider) are exercised by no case
    (`probes.signed-native` and `probes.resource` have none); §27.5's
    overhead has no on-target case.
  - PR-047 is a row of `tarwin-probe/decisions.md` (`:46`) and not of
    `docs/decisions.md` (section 38).
  - Run here at 6700 on QEMU 6.2 (`sh conformance/check-probes-guest.sh`):
    no verdict. The host tool and the aarch64 image were built; the
    run then waited on the machine's compiler queue and ended when the
    workspace's file system went away under it. The ten cases were
    not seen to pass or fail here.

### §28 Observability and debugging — Partial

- §28.1: `tarwin-trace/Sources/TarwinTrace/KernelLog.swift:3`. §28.2: rings
  `Rings.swift`, user records `UserTrace.swift`, Perfetto export
  `tarwin-trace/export/Sources/PerfettoExport/Perfetto.swift`. §28.3:
  `PerformanceSample.swift:9`. §28.4 rule 2: 1 MiB record `Panic.swift:7`,
  `PanicCapture.swift`. §28.4 rule 3:
  `tarwin-trace/debug-image/Sources/TarwinDebugImage/KernelDump.swift`.
  §28.5: `tarwin-trace/debug-image/Sources/TarwinDebugImage/RemoteProtocol.swift`.
- §28.2 shared rings: `tarwin-trace/Sources/TarwinTrace/RingMemory.swift`
  (`KernelTraceRingLayout`, kernel side `KernelTraceRingMemory`, service side
  `KernelTraceRingView`, all CPUs behind one gate `KernelTraceRings`; OB-037,
  OB-038). Every §28.2 kernel event has an emit function on `KernelObserver`
  (`tarwin-trace/observe/Sources/TarwinObserve/Observer.swift`); scheduler,
  block and power events are adapted from their packages' own event types
  (`TarwinObserveSites/Sites.swift`).
- §28.1 shared ring and writer: `tarwin-trace/Sources/TarwinTrace/LogMemory.swift`
  (`KernelLogRingLayout`, service side `KernelLogRingView`, any-CPU writer
  `KernelLog` with the one-compare disabled site, counted losses and the
  panic log tail; OB-044, OB-045).
- §28.4 rule 2 tails: `tarwin-trace/Sources/TarwinTrace/PanicTails.swift`
  (`KernelTraceRings.tail`, `KernelLog.tailBytes`, and the readers
  `panicTraceTailItem` and `panicLogTailEntry`; OB-047). The panic side
  reads them through `tarwin-panic/record` (`StoppedMachineSnapshots`,
  `writePanicRecord`; PN-038, PN-039), on real rings in the live probe and
  the hosted kernel. **Gap:** the linked kernel does not call it yet.
- **Gap:** no booted kernel image constructs the observer and maps the ring
  regions into a trace service; the interrupt, page-fault, network and
  fence adapters (OB-060, OB-061) are therefore called by no kernel path
  yet.
- **Gaps, read at 2449:**
  - §28.1: the seventeen categories are `KernelCategory`
    (`Rings.swift:1`) and the one-compare filter is `KernelLogFilter`
    (`KernelLog.swift:73`), but no source outside
    `tarwin-trace` and tests imports `TarwinTrace`, so no kernel package
    writes a log entry under any category, and `LogCallContext` has
    conformers only in host tests
    (`tarwin-syscall/providers/Tests/TarwinProviderTests/ProviderTests.swift:1038`,
    `libtessera/Tests/LibTesseraNativeTests/Support.swift:90`).
  - §28.3: the `PerformanceSession` object and its owner and `Debug`
    scope rule are in `Native.swift:7` and `ObjectAuthority.swift:6`; the
    sample record and its sources (frame pointers, shadow stack, SPE, PEBS,
    IBS) in `PerformanceSample.swift`; the frame-chain walk checked against
    the shadow stack in `Sample.swift` (`sampleChain`). The counters are in
    `tarwin-trace/counters` (OB-050 to OB-052): the machine-wide session
    table `Sources/TarwinCounters/Sessions.swift`, per-CPU scheduling at
    the context switch, tick and overflow `CpuCounters.swift`, and the
    units `ArmPmu.swift` (PMUv3), `X64Pmu.swift` (Intel architectural
    monitoring, AMD core counters and PerfMonV2) and `RvPmu.swift` (SBI
    PMU, Sscofpmf), over the register accessors in
    `Sources/TarwinCountersAsm`. Evidence: host tests against a model of
    each unit's registers (`counters/tests/TarwinCountersTests`), the
    scale benchmarks `ScaleBenchmarks.swift`, and on a QEMU aarch64 CPU
    `counters/tests/Aarch64CounterProbe/run.sh` (cycles and instructions
    per session, the privilege filter, one sample a period). Still open:
    - nothing constructs it: the session calls are bound to the counters
      in `counters/Sources/TarwinCounterCalls/Calls.swift`
      (`performanceSessionCall`, `performanceSessionDestroyed`; OB-053,
      tests `counters/tests/TarwinCounterCallsTests`), but no composition
      gives `CounterSessions` its memory or a CPU its `CpuCounters`, no
      scheduler calls `switched` or `reap`, no system-call provider calls
      `performanceSessionCall`, and the kernel image build
      (`tessera/build/tarwin-kernel/build-kernel.sh`) does not list the
      package; `TarwinCounterCalls` has been compiled for the host only
      (this entry, written at 2637, was removed by the push that landed as
      2643 and restored at 2645, when both functions still had no caller
      outside their tests);
    - no architecture package routes a unit's overflow interrupt (the PMU
      PPI, the local APIC performance vector, the rv64 counter-overflow
      interrupt) to `CpuCounters.overflow`; the aarch64 probe polls the
      overflow flags with interrupts masked;
    - the x64 and rv64 units have run only against their register models:
      QEMU's TCG x86 CPU has no counters and the rv64 probes boot without
      SBI firmware;
    - the statistical profiling extensions are programmed in the units
      (OB-054 to OB-058): Arm SPE in `ArmProfiling.swift` (the profiling
      buffer and its packet decoder), Intel PEBS (the debug store area,
      record formats 2 to 5) and AMD IBS operation sampling in
      `X64Profiling.swift`; `CpuCounters.overflow` hands each sample they
      record to its session as a `PreciseSample`, and
      `performanceSampleSource` (`TarwinCounterCalls`) turns it into the
      record's backend and leading instruction. Evidence: host tests
      against models of the extensions' registers and buffers
      (`counters/tests/TarwinCountersTests/ArmProfiling.swift`,
      `X64Profiling.swift`), the benchmark
      `preciseSampleCostIsFlatInSessionsAndInSamplesTaken`, and the QEMU
      aarch64 probe, whose CPU has no SPE, checking that the unit then
      touches none of its registers. Still open: none has run on a CPU
      that has the extension (QEMU's TCG CPUs emulate none of the three);
      no composition calls `useProfiling` with a buffer page, and no
      architecture package routes the SPE buffer interrupt (PMBIRQ) or the
      IBS local vector to `CpuCounters.overflow`; a session whose event
      the extension does not sample (anything but instructions on SPE,
      but cycles on IBS, a non-branch event on PEBS before the baseline)
      and a second sampling session on the same CPU are sampled by the
      counter's interrupt.
    - At 2750 (AH-041, landed at 2742): the hosted machine has a
      performance monitoring unit as registers
      (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PerformanceUnit.swift`,
      `installPerformanceUnit`, `HostedPerformanceUnit`): up to eight
      counters of stated widths and events, overflow status and interrupt,
      and an optional statistical profiling extension with a bounded
      record buffer, with the members of `CounterHardware` by name; tests
      `Tests/TarwinArchHostedMachineTests/PerformanceUnitTests.swift`.
      **Gap:** AH-041 says "the conformance in tarwin-trace is a wrapper";
      that wrapper does not exist. `HostedPerformanceUnit` is named by no
      source outside `tarwin-arch-hosted`, and
      `tarwin-trace/counters/Package.swift` does not depend on the hosted
      package, so `CpuCounters`' multiplexing, wrap handling and precise
      sampling have not run over it and the hosted kernel has no
      performance session; the open items above are unchanged.
    - At 3629 (OB-062): the wrapper exists, the nested package
      `tarwin-trace/counters/hosted` (`TarwinCountersHosted`).
      `HostedCounterUnit` (`Sources/TarwinCountersHosted/Unit.swift`) is
      `HostedPerformanceUnit` as `CounterHardware`, and `HostedCounters`
      (`Counters.swift`) gives `CounterSessions` its memory and each CPU
      of a hosted machine its `CpuCounters`, with the context switch, the
      tick, the profiling interrupt and the session calls as entries run
      on the calling CPU. `CpuCounters`' multiplexing, wrap folding,
      period sampling and precise sampling now run over registers that
      wrap, interrupt and record by themselves, and a system session
      stopped on one CPU is collected from the others by remote call
      (`tests/TarwinCountersHostedTests/HostedCounters.swift`, with the
      switch-cost benchmark at 16 and 40,000 sessions). Running them
      there found that `CpuCounters.scheduleIn` took the first counter a
      unit offered and gave up when it was too narrow for a unit without
      an overflow interrupt, although a 64-bit counter stood free; it now
      asks the unit again with that counter excluded. **Gap that
      stands:** the hosted kernel (`tessera/build/tarwin-hosted`) does not
      depend on the package, so its scheduler calls neither `switched`
      nor `tick`, its interrupt handler does not route `.performance` to
      `interrupt`, and it still has no performance session.
  - §28.4 rule 2 ("and to the firmware's persistent error store where one
    exists"): the store is ACPI's Error Record Serialization
    Table: a bounded instruction interpreter, the panic record framed as a
    CPER section, and collection and clearing at the next boot
    (`tarwin-trace/Sources/TarwinTrace/FirmwareErrorStore.swift`, OB-048),
    tested against a simulated store. No composition supplies an
    `ErstPlatform` (the table, register and physical-memory access), so no
    booted image writes a firmware store, and nothing has run against real
    firmware.
  - §28.5 ("Release images contain no kernel debugger"): the image build
    has one kind of image and lists `TarwinDebugImage` among its modules
    (`tessera/build/tarwin-kernel/build-kernel.sh:101`). Nothing in the
    composition calls the stub and the link drops unreached sections
    (`--gc-sections`, line 186), so today's image carries none, but no
    release or debug switch enforces the rule, and no transport (network
    or serial) is bound to `DebugTransport`
    (`tarwin-trace/debug-image/Sources/TarwinDebugImage/Transport.swift:5`).
  - `KernelObserverPlatform`, `CrashSnapshot` and `TraceCallContext` have
    conformers only in host tests; `PanicSnapshots` only there and in
    `tarwin-panic/tests/LivePanicProbe`.
- Re-read clause by clause at 2645. The gaps of 2449 stand, with these
  changes of fact:
  - §28.1: `TarwinTrace` is now imported outside its package by
    `tarwin-panic/record/Sources/TarwinPanicRecord/PanicRecord.swift`
    (whose `StoppedMachineSnapshots`, `:83`, is the one `PanicSnapshots`
    in non-test sources) and by the conformance guest. Still no kernel
    package writes a log entry under any of the seventeen categories.
    `LogCallContext` has a third conformer,
    `libtessera/Tests/TargetProbe/Kernel.swift:202` (`ServiceContext`),
    which runs on QEMU but digests each record into the probe's state
    instead of writing `KernelLog`'s ring; the other two are at
    `tarwin-syscall/providers/Tests/TarwinProviderTests/ProviderTests.swift:1062`
    and `libtessera/Tests/LibTesseraNativeTests/Support.swift:90`. "Kernel
    log entries reach the logger service through a ring": no logger
    service and no mapping of the ring into one exist.
  - §28.2 ("The trace service exports traces in the Perfetto trace
    format"): the exporter is a host library
    (`tarwin-trace/export/Sources/PerfettoExport/Perfetto.swift`); there is
    no trace service process to run it. "user trace events written by
    LibTessera's `Trace` calls into per-thread rings without system
    calls": `TraceCallContext` still has conformers only in host tests
    (`ProviderTests.swift:1190`, `Support.swift:90`), so no kernel gives a
    thread its ring.
  - §28.4 rule 2: `ErstPlatform` has a second test conformer over the
    hosted machine,
    `tarwin-panic/tests/HostedPanic/Tests/HostedPanicTests/HostedErrorStore.swift:8`;
    none in non-test sources.
  - §28.5: `TarwinDebugImage` is at `build-kernel.sh:116` and
    `--gc-sections` at `:211`; the build still has no release or debug
    switch.
  - §28.5 at 4581 ("over the network or a serial line"): the hosted
    machine now models the serial line (AH-048, section 5); nothing
    joins `TarwinDebugImage`'s remote protocol to it or to any UART.
  - Evidence on a target, new at 2629 (AC-033): six Trace cases of the
    conformance guest run `TarwinTrace` on the aarch64, x64 and rv64 QEMU
    machines (`conformance/guest/Sources/GuestCases/Trace.swift:1690`:
    `trace.log-filter-ring`, `trace.counters-ownership`,
    `trace.per-cpu-events`, `trace.user-ring`, `trace.monotonic`,
    `trace.counter-callchains`; `conformance/check-trace-guest.sh`). The
    rings are written by every CPU of the guest and read back through the
    service-side views. What they do not show, by AC-033's own statement:
    the counter unit a session programs and the stack a sample walks are
    memory the case builds, not a PMU and not a live thread, and no trace
    or logger service runs.
    Not run to a result here: a run of `check-trace-guest.sh` begun at
    2645 had built the aarch64 guest only after some fifteen minutes on
    the shared machine and was stopped when the tree moved to 2679 under
    it.

- §28.1 at 2868 (PW-069 to PW-071, folded at 2904): the power and
  thermal paths have log sites, the nested package `tarwin-power/log`
  (`TarwinPowerLog`): a `PowerLogEvent` for a state change, a refused
  sleep, a pending recovery, the end of a shutdown, a wake lock that
  expired or was revoked and an unanswered device under category
  `power`, and for a change of the thermal state in force under
  `thermal` (`tarwin-power/log/Sources/TarwinPowerLog/PowerLog.swift:49`,
  `:299`, `:315`); the thermal poll logs a change, not every poll
  (`ThermalLogState`, `:272`). It is the third importer of `TarwinTrace`
  outside that package, after `tarwin-panic/record` and the conformance
  guest. **Gap that stands:** no source imports `TarwinPowerLog` (the
  host-suite registry names its tests,
  `conformance/Sources/HostSuites/Registry.swift:582`), so the sites are
  called by their tests. Of the seventeen categories three now have a
  site (`power`, `thermal`, and `panic` through `tarwin-panic/record`),
  and no kernel path writes an entry under any.

- §28.3 at 3633: the entry "At 3629 (OB-062)" above was written by the
  change's author (the change of 3639). Read here against the sources
  and it stands: `HostedCounterUnit`
  (`tarwin-trace/counters/hosted/Sources/TarwinCountersHosted/Unit.swift:10`),
  `HostedCounters` (`Counters.swift:28`), ten tests, run here and
  passed; and no source outside the package imports
  `TarwinCountersHosted`, so the gap it states stands as well.

- §28.4 rule 3 at 4399 (OB-063 to OB-066, folded at 4400; read, tests
  not run). "Debug images include a polled storage writer for the boot
  device that writes full kernel memory dumps to a dump partition":
  `tarwin-trace/debug-image` now has the writers. `writeKernelDump`
  (`Sources/TarwinDebugImage/KernelDump.swift:237`) plans every extent
  before the first write, clears the header block, writes the extent
  table and the payload and commits the header last (block format,
  version 2; `readKernelDumpHeader` `:357` and `verifyKernelDump` `:415`
  read it back). It writes through `PolledBlockDevice`
  (`PolledStorage.swift:105`), which `PolledNvme` (`PolledNvme.swift:49`:
  controller reset, one admin and one I/O queue pair, no interrupt) and
  `PolledVirtioBlock` (`PolledVirtioBlock.swift:91`: version 1 devices
  over MMIO or PCI, one split queue) implement over a work area
  reserved at boot (`PolledWorkArea`, `:30`) and registers reached
  through `PolledDeviceAccess` (`:17`); memory is copied through the
  work area and the device is never given the address of dumped
  memory. **Gaps that remain:**
  - No source outside the tests conforms to `PolledDeviceAccess`,
    constructs a `PolledWorkArea`, a `DumpPartition` or either device,
    or calls `writeKernelDump` (searched in every package and
    `tessera/build`). The linked kernel's hook answers false
    (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift:314`
    to `:316`, "this image has none"), so `PanicCoordinator`
    (`tarwin-panic/Sources/TarwinPanic/PanicCoordinator.swift:353`)
    records no dump on any image, debug or release; nothing reserves
    the work area at boot or finds the dump partition.
  - "the boot device": the two writers cover NVMe and virtio-blk.
    `drivers/` also has UFS and USB storage drivers, and there is no
    polled writer for either, so an image that boots from one of them
    has no dump writer.

- §28.4 rule 3 at 4873 (OB-067, folded at 4943; read, tests not run).
  The second gap of the 4399 entry above ("there is no polled writer"
  for UFS or USB storage) is closed for UFS: `PolledUfs`
  (`tarwin-trace/debug-image/Sources/TarwinDebugImage/PolledUfs.swift:100`)
  is a `PolledBlockDevice` over the standard host controller interface:
  it resets the controller, starts the link and raises it from the
  low-speed mode a reset leaves (`PolledUfsLink`, `:28`, by default
  gear 3), then issues one request at a time in slot 0 with no
  interrupt, completion read from the doorbell. Tests
  `debug-image/tests/TarwinDebugImageTests/KernelDump.swift` and
  `PolledUfsModel.swift` (a model written from the standards);
  benchmark in `DumpScaleBenchmarks.swift`. **Gaps that stand:** the
  first of the 4399 entry (no source outside the tests conforms to
  `PolledDeviceAccess` or constructs a device: `PolledUfs(` is named
  only by `KernelDump.swift:134` of the tests, and the linked kernel's
  dump hook still answers false,
  `tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift:315`);
  USB storage has no polled writer; the decision states that
  controllers "whose link needs vendor register or PHY programming
  after a reset are not served" and that the writer is "Not yet run
  against a controller or QEMU's `ufs` device". OB-067 is recorded in
  `tarwin-trace/decisions.md`, not in `docs/decisions.md`.

- Re-read clause by clause, caller by caller, at 5719 (last re-read at
  2645). Importers of the section's modules outside `tarwin-trace`, in
  sources that are not tests, searched in every package and in
  `tessera/build`: `TarwinTrace` by the linked kernel
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift`),
  `tarwin-panic/record`, `tarwin-panic/recovery`
  (`BootDiagnostics.swift`), `tarwin-power/log` and the conformance
  guest; `TarwinDebugImage` by the conformance guest alone;
  `TarwinObserve`, `TarwinObserveSites`, `TarwinCounters`,
  `TarwinCounterCalls`, `TarwinCountersHosted` and `PerfettoExport` by
  nothing. The hosted kernel (`tessera/build/tarwin-hosted`) depends on
  none of them.
  - §28.1 ("The kernel logs through the system logging framework under
    subsystem `tessera.kernel`"): unchanged in the linked kernel, which
    constructs no `KernelLog` and no `KernelLogFilter`; outside
    `tarwin-trace` and tests they are constructed by the conformance
    guest (`conformance/guest/Sources/GuestCases/Trace.swift:959`) and,
    the filter alone, by `tarwin-panic/record`
    (`PanicRecord.swift:53`). The seven levels are those of LibTessera's
    `LogLevel` in the same order (`KernelLog.swift:33`,
    `libtessera/Sources/LibTesseraNative/Diagnostics.swift:6`), and a
    log list is compiled into the 119 outcomes when it is installed
    (`KernelLogFilter.init?(subsystemByteCount:…)`, `KernelLog.swift:116`);
    **gap:** no call, service message or boot option reaches that
    initializer, so nothing can set "what is recorded per category" on
    a kernel. `LogCallContext` has a fourth conformer and the first in
    a kernel: the hosted kernel's `CallContext`
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/DiagnosticsIntegration.swift:28`),
    reached from its dispatch (`Calls.swift:615`). It appends to
    `KernelLogRing` (`DiagnosticsIntegration.swift:137`), an array of
    256 records of Swift strings kept by that kernel, and prints each
    to the host console; it is not `KernelLog`'s ring, no filter is
    applied, and nothing reads it ("the ring never leaves the kernel in
    the hosted harness", its own comment). The target probe's conformer
    is now at `libtessera/Tests/TargetProbe/Kernel.swift:413`. "Kernel
    log entries reach the logger service through a ring": still no
    logger service on any kernel.
  - §28.2 ("Per-CPU trace rings shared with the trace service carry
    kernel trace events"): the nine kinds of the sentence are the first
    nine of `TraceKind` (`Rings.swift:5`). `KernelTraceRings` is
    constructed by the conformance guest alone (`Trace.swift:227`,
    `:478`) and `KernelObserverPlatform` is still conformed to only by
    tests, so no kernel path emits one event; the gap of the first
    entries stands as written. ("user trace events written by
    LibTessera's `Trace` calls into per-thread rings without system
    calls"): **gap, and open question 36.** What exists is the
    opposite path: the call table has six trace calls
    (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:130` to
    `:135`), `TraceCalls`
    (`tarwin-syscall/providers/Sources/TarwinKernelCalls/TraceCalls.swift:26`)
    is their provider, and LibTessera enters the kernel for each of
    them, the enabled check included
    (`libtessera/Sources/LibTesseraNative/Diagnostics.swift:87`: "a
    disabled category then costs one call"). The ring a thread would
    write without a call is `UserTraceProducer`
    (`tarwin-trace/Sources/TarwinTrace/UserTrace.swift`), constructed by
    the guest case alone (`Trace.swift:600`); no source maps one into a
    process and no startup field names one. `TraceCallContext` still
    has no conformer outside tests; the hosted kernel's dispatch lists
    `LogCalls` and not `TraceCalls`. ("The trace service exports traces
    in the Perfetto trace format"): no source imports `PerfettoExport`.
  - §28.3: unchanged since the entries of 3629 and 3633.
    `performanceSessionCall`
    (`tarwin-trace/counters/Sources/TarwinCounterCalls/Calls.swift:31`)
    has no caller outside its tests, although the call table has the
    four session calls (`CallNumbers.swift:141` to `:144`); `sampleChain`
    is called outside `tarwin-trace` by the guest case alone
    (`Trace.swift:1493`).
  - §28.4 rule 1 ("User-space crashes produce reports (section 11.4)
    for the crash handler service"): `captureCrashReport`
    (`CrashReport.swift:125`) and `CrashReportWriter` (`:34`) are named
    by no source outside `tarwin-trace`, and `CrashSnapshot` is
    conformed to by one test fixture. The decision that a report is due
    exists (`tarwin-task/Sources/TarwinTaskCore/ExceptionRouting.swift:103`,
    `.processTerminated(recordCrashReport: true)`); nothing acts on it,
    and no crash handler service exists.
  - §28.4 rule 2: the second entry's "**Gap:** the linked kernel does
    not call it yet" is superseded. The linked kernel finds the
    panic-record extent in the memory map of the boot information block
    (`Panic.swift:74`, `establishPanicPath`, bounded by
    `PanicLayout.maxBytes`, the 1 MiB of the rule) and its panic path
    writes the record there with `capturePanic` (`:303`). What the
    record holds against the rule's list: "registers of every CPU,
    backtraces": of the one processor the composition starts (`:255`);
    "the tail of the kernel log": the bytes of the panic cause
    (`logBytes`, `:278`), since the kernel keeps no log; "and trace":
    nothing (`traceBytes` is 0, `:279`). It does not go through
    `tarwin-panic/record` (`StoppedMachineSnapshots`), which reads real
    rings and is still used only by the live probe and tests. "and to
    the firmware's persistent error store where one exists": the
    persist and mirror closures are empty (`:306`), `ErstStore` is
    constructed by no source outside tests, and `ErstPlatform` has no
    conformer outside tests. "the logger service collects it at the
    next boot": `collectPanic` (`Recovery.swift:6`) has no caller
    outside its tests. At its next boot the linked kernel reads the
    cause of the record the previous kernel left and publishes its
    twelve code bytes in the boot record page (`Panic.swift:112` to
    `:122`); the record "stays where it is until a panic of this kernel
    replaces it" (its comment), so nothing archives or clears it. The
    other reader is `BootDiagnosticSource` of the recovery module
    (section 30), which no boot set holds.
  - §28.4 rule 3 at 5684 (OB-068; read): the first gap of the 4399
    entry is narrowed and OB-067's "Not yet run against a controller or
    QEMU's `ufs` device" is superseded. The conformance guest case
    `trace.debug-dump`
    (`conformance/guest/Sources/GuestCases/TraceDump.swift:330`) is a
    composition of the writers on a machine: it conforms to
    `PolledDeviceAccess` over the guest's register accessors (`:27`),
    finds QEMU's NVMe controller, virtio block device and UFS host
    controller on the PCI root bus, reserves the work area between
    guard pages and has each write a dump of three ranges of seeded
    memory to a dump partition; a partition too small is refused whole
    and a release image writes nothing (`:186`). The host half
    (`tarwin-trace/debug-image/tests/TarwinDebugImageTests/GuestDumpEvidence.swift`,
    `guestDumpsOnQemuDevicesHoldTheMemoryTheGuestDumped`) reads the
    three disk images, verifies each dump, compares every payload byte
    with the regenerated memory and requires every byte outside the
    dump to be the filler. Running it found that `PolledUfs` treated
    the unit attention every unit raises after a reset as fatal; it now
    reads the outcome from the SCSI status. **Not run here:**
    `conformance/check-dump-guest.sh` requires QEMU 8.2 or later for
    the UFS device (`:27`) and this machine's QEMU is 6.2; the host
    test, run here without a capture, is skipped by its own condition.
    **Gaps that stand:** the composition is the guest's, not a
    kernel's: the linked kernel's dump hook still answers false
    (`Panic.swift:316`) and its image kind is the constant `.release`
    (`:132`), so no kernel reserves a work area, finds a dump partition
    or writes a dump; USB storage has no polled writer; on QEMU's UFS
    model the link stays in the low-speed mode (OB-068's own
    statement); bus address equals physical address on these machines,
    so the writers have not run behind an IOMMU. OB-068 is in
    `tarwin-trace/decisions.md`, not in `docs/decisions.md`.
  - §28.5 ("Debug images include a kernel debugger stub … Release
    images contain no kernel debugger"): `handleDebugPacket`
    (`tarwin-trace/debug-image/Sources/TarwinDebugImage/RemoteProtocol.swift:151`)
    and `DebugTransport` (`Transport.swift:5`, whose `connect` takes the
    stop of every CPU and refuses an image that is not a verified debug
    image, `:15`) are named by no source outside `tarwin-trace`.
    `TarwinDebugImage` is now at `build-kernel.sh:144` and
    `--gc-sections` at `:258`; the build still has one kind of image,
    and since the kernel's image kind is a constant there is no debug
    image to hold a stub. The catalogue names `trace.stop-all` and
    `trace.release-no-debugger`
    (`conformance/Sources/Acceptance/Catalog.swift:66`); the guest has
    no case of either name, so both rest on the host suite
    `trace.debug-image` (`conformance/Sources/HostSuites/Registry.swift:469`).
  - Status stays Partial. Of the section's sentences a kernel performs
    two in part: the linked kernel writes a panic record to the
    reserved RAM region (rule 2, without the log, the trace or the
    firmware store), and the hosted kernel accepts `Log.write`. No
    kernel logs under a category, fills a trace ring, has a
    performance session, produces a crash report, writes a dump or
    holds a debugger stub.

- Folded at 6700 (AH-057, the change of 6618; read, tests not run),
  §28.4 rule 2 ("and to the firmware's persistent error store where
  one exists"). The hosted machine now has such a store:
  `HostedFirmwareErrorStore`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/FirmwareErrorStore.swift:50`),
  an ACPI ERST on the reset domain (`installErrorStore`, `:488`) whose
  operations take time, are lost with a reset that arrives before they
  finish, and survive a soft reboot; `HostedErrorStoreAccess` (`:509`)
  reaches it in the member shapes of `ErstPlatform` (table bytes,
  registers, the address range as physical memory, a delay). **Gap
  that stands:** nothing joins the two. `HostedErrorStoreAccess` does
  not conform to `ErstPlatform` (`tarwin-arch-hosted` does not depend
  on `tarwin-trace`), and its tests drive the store with an
  interpreter of their own
  (`tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/FirmwareErrorStoreTests.swift:10`,
  `ErrorStoreKernel`), not with `ErstStore`
  (`tarwin-trace/Sources/TarwinTrace/FirmwareErrorStore.swift:320`).
  The conformers of `ErstPlatform` are still the three of tests
  (`tarwin-trace/tests/TarwinTraceTests/FirmwareErrorStore.swift:41`,
  `:506`; `tarwin-panic/tests/HostedPanic/Tests/HostedPanicTests/HostedErrorStore.swift:8`,
  which models a store of its own rather than using the new one), no
  kernel composition constructs `ErstStore`, and the linked kernel's
  persist closure is still empty, so no panic record reaches a
  firmware store on any machine. What changed is that the store a
  hosted kernel would write to now exists.

- Folded at 7912 (OB-069 to OB-072, the change of 7877; read, tests
  run), §28.5 ("a kernel debugger stub speaking the GDB remote
  protocol (used by LLDB) over the network or a serial line; it stops
  all CPUs while connected"). Until this change the stub had a
  protocol and a transport and nothing that stopped a processor or
  drove a line.
  - "it stops all CPUs while connected": `DebugStopBoard`
    (`tarwin-trace/debug-image/Sources/TarwinDebugImage/StopAll.swift:14`,
    OB-070) is a generation word, a count of parked processors and,
    for each processor, a state word and its saved registers, in
    memory the composition reserves. `stopAll` signals every other
    processor once and waits, bounded, until each has parked; when
    one does not the stop is withdrawn and the connection refused.
    The stub shows processors as threads (OB-069) and serves a
    target description for the three architectures
    (`TargetDescription.swift:5`, `DebugTargetArchitecture`).
  - "a serial line": `PolledSerial16550` (`Serial16550.swift:13`,
    OB-071), polled with interrupts off, over register access the
    composition gives (`DebugSerialRegisters`, `:8`).
  - On a target (OB-072): the conformance guest's case
    `trace.stop-all`
    (`conformance/guest/Sources/GuestCases/TraceStopAll.swift:370`)
    composes the transport, the board, the serial port (a PCI serial
    function) and the description on the aarch64, x64 and rv64 QEMU
    machines, and `conformance/check-stop-guest.sh` attaches LLDB
    from the host and holds what LLDB printed to what the guest
    stopped. This supersedes "the guest has no case of either name"
    in the entry above for `trace.stop-all`; the guest still has no
    `trace.release-no-debugger`.
  - Run here: the stop, remote and transport tests of
    `tarwin-trace/debug-image` (26 passed).
    `conformance/check-stop-guest.sh` was not run to a result here: a run
  of the aarch64 machine with two processors built the image and was
  refused by the case itself, which requires three to 64 processors
  (`TraceStopAll.swift:282`), and the run with the script's default of
  four was not repeated, so the on-target evidence is the change's own
  statement.
  - Not in the specification, chosen by OB-069 to OB-072 and recorded
    here: processors as GDB threads, refusing a partial stop, the
    16550 as the line, and, in the guest, refusing continue, step and
    writes to the stub's own processor. OB-072 states that kernel
    threads that are not running are not listed. No contradiction
    with §28.5 was found. The four rows are in
    `tarwin-trace/decisions.md` only.
  - **Gaps that stand.** No source outside `tarwin-trace` and the
    conformance guest names `DebugStopBoard`, `PolledSerial16550` or
    `DebugTargetArchitecture`: the linked kernel
    (`tessera/build/tarwin-kernel`) composes no stub and its build
    still has one kind of image, so "Debug images include" and
    "Release images contain no kernel debugger" are still held by no
    image. The guest's stub cannot resume and stop again (continue
    and step are refused), "over the network" has no transport on a
    target, and the guest is the kernel packages on a bare machine,
    not a kernel with a system-call boundary. The status stays
    Partial.

### §29 Updates and soft reboot — Mechanism

- Package `tarwin-update` (decisions UP-001 to UP-027), host tests
  `tarwin-update/tests/TarwinUpdateTests`, benchmark
  `tarwin-update/Sources/tarwin-update-bench`.
- §29.1: `tarwin-update/Sources/TarwinUpdate/TrainInstall.swift`
  (`verifyTrain`, `installTrain`: verify manifest, boot set and delta, apply
  the delta to a snapshot in the slot not running, arm the slot); train
  manifest `TrainManifest.swift`; delta `SystemDelta.swift`.
- §29.2: path choice from the manifest's change flags `UpdatePath.swift`
  (`updatePath`); activation without reboot, per-process snapshot bindings
  and retirement "when no process uses it" `LiveActivation.swift`
  (`LiveSnapshots`, `activateSystemSnapshot`).
- §29.3: the sequence of steps 1 to 3 and the boot information block for the
  next kernel `SoftReboot.swift` (`softReboot`, `softRebootBootInfo`); step 4's
  3 s target as a check on two instants (`softRebootWithinTarget`, UP-014).
  PCR 12: `tarwin-boot/Sources/TarwinBoot/RootMeasurement.swift:11`.
- **Gaps:** every collaborator is a protocol declared in the package
  (`TrainAuthority`, `SystemSnapshotStore`, `BootSetStore`,
  `LiveActivationPlatform`, `SoftRebootPlatform`). Since 2441 one has an
  implementation: `TrfsSlotVolumes` (`SystemVolume.swift:85`, UP-018) is the
  `SystemSnapshotStore` over TRFS media, applying a delta as sectors appended
  past the published tail and publishing by the anchor; its tests install
  onto a real `TrfsVolume`. The others are implemented only in the package's
  tests. The update service's own work exists as `TrainDownload` and
  `applyDownloadedTrain` (`UpdateService.swift`, UP-023, UP-024: resumable
  download checked against the signed manifest, install, live activation),
  but no process runs it and no transport implements `TrainTransport`.
  `EspBootSets.swift` (UP-027) writes a slot's archive and detached
  signature to the EFI system partition at the paths `tarboot` opens; its
  tests read them back through `Tarboot`'s path and the TRFS package's FAT
  reader, but no running kernel hands it the partition's block device.
  There is no
  block device handed to `TrfsSlotVolumes` in a running kernel, no service
  restart on the new snapshot (§29.2), and for §29.3 no DeviceKit quiesce.
  The memory reserved for soft reboot, the next kernel's memory map
  (`SoftRebootMemory.swift`, UP-020), the reserved trampoline for the three
  ISAs (`tarwin-update/trampoline/`, `SoftRebootJump.swift`, UP-021) exist in
  the package, and `tarwin-update/tests/SoftRebootProbe/run.sh` performs a
  soft reboot on QEMU for aarch64, x64 and rv64 with a second processor
  parked through PSCI, INIT and SBI HSM (UP-022). That probe uses a model
  TPM and slot variable, a probe boot-set container instead of the §6.3
  archive, and stops the clock when the new kernel has accepted the handoff,
  so step 4's target up to "system services running again" is unmeasured.
  Nothing in the kernel image reserves the range or calls `softReboot`.
- At 2450: the PCR 11 and PCR 12 measurements of an update go through
  TarwinBoot's TPM port (`tarwin-update/Sources/TarwinUpdate/Measurement.swift`,
  `UpdateMeasurements`, UP-019), and live activation mounts the system
  image by TRFS's measured mount (`LiveActivation.swift`). The platform
  protocols of the package (`BootSetStore`, `LiveActivationPlatform`,
  `SoftRebootPlatform`, `TrainAuthority`, `RequiredDriverInventory`) still
  have conformers only in host tests, and `TarwinUpdate` is not in the
  linked kernel's module list (Overall 4).
- Re-read at 2573. The path choice is as written
  (`tarwin-update/Sources/TarwinUpdate/UpdatePath.swift:45`): a firmware or
  `tarboot` change reboots through firmware (last sentence of §29.3); live
  activation only when the train records no kernel change and the running
  kernel and system-call table are the train's, digest for digest (§29.2);
  otherwise soft reboot inside the handoff window (§33.4). **Gap, §29.2
  ("Each train records whether its kernel and LibTessera's system-call
  table differ"):** the comparison takes the running side as
  `RunningSystem` (`UpdatePath.swift:6`: train, slot, kernel digest, table
  digest), which only the benchmark, the soft-reboot probe and the tests
  construct. Nothing computes a digest of the generated call table
  (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`) for it: the
  `call-index` tool writes the table and no digest, so a kernel has no
  value to report.
  Closed as a mechanism at 2618 (UP-030, UP-031; read at 2620): the
  table has a digest (`SystemCallTableHasher`,
  `tarwin-update/Sources/TarwinUpdate/CallTable.swift:15`), generated
  from `CallNumbers.swift` into `runningSystemCallTable`
  (`RunningCallTable.swift:6`) and held to it by a test
  (`tests/TarwinUpdateTests/RunningSystemTests.swift:97`); the kernel
  digest is the one the boot set's archive records for its kernel member
  (`TarwinUpdateAuthority/RunningKernel.swift:33`), and the installer and
  soft reboot refuse a train whose manifest names another kernel than
  its boot set carries (`TrainInstall.swift:194`, `SoftReboot.swift:230`).
  `runningSystem` (`RunningKernel.swift:48`) builds the running side from
  the boot set the boot information block names. **Gap that remains:**
  no kernel calls `runningSystem`; outside the package its only users
  are tests and the benchmark, `TarwinUpdate` is not in the linked
  kernel, and the generated digest is of the source table, with nothing
  yet holding a linked image's dispatch table to it.
- At 2594 (UP-028, landed at 2586), §29.1 with §6.3 and §6.5: a train's
  manifest (revision 3) names the slot its boot set is for. A system takes
  only the manifest for the slot it is not running from: the download
  refuses another before it requests a payload byte
  (`tarwin-update/Sources/TarwinUpdate/UpdateService.swift:195`,
  `wrongSlot`), the installer before it writes
  (`TrainInstall.swift:162`), and both the installer and soft reboot
  require the authenticated boot set to name that slot
  (`TrainInstall.swift:181`, `SoftReboot.swift:232`, `bootSetMismatch`).
  Before it, the one boot set of a train was written to whichever slot
  was inactive, and `tarboot`, which admits a set only in the slot its
  signed configuration names (`tarboot/Sources/Tarboot/BootConfiguration.swift:59`,
  BO-019), refused it on every device running from the slot the set was
  built for. The specification did not say how the signed slot of §6.3
  and the selection of §6.5 compose; it does now (TW-035, see
  "Corrections"). The `update` target of `conformance/fuzz` holds the
  installer to it (FZ-015, §34). **Gap, §6.5 rule 4:** the recovery boot
  set "can reinstall both slots", which under TW-035 needs a boot set
  signed for each of A and B. Since 2641 the reinstallation exists
  (`reinstallSlot`, `Sources/TarwinUpdate/RecoveryReinstall.swift:54`,
  UP-032: one manifest, boot set and whole system image per slot, see
  §6); nothing builds a recovery image that carries or fetches them. The other gaps of this section are unchanged:
  `TrainTransport`, `LiveActivationPlatform` and `SoftRebootPlatform`
  have conformers only in tests, the benchmark, the fuzz harness and the
  soft-reboot probe (searched at 2594; `EspBootSets` is the one
  `BootSetStore` in the package's sources).
- At 2600 (UP-029, landed at 2598), §29.1 ("verifies them"):
  `TrainAuthority` has its implementation for a real installation,
  `PlatformTrainAuthority`
  (`tarwin-update/Sources/TarwinUpdateAuthority/PlatformTrainAuthority.swift:93`):
  a boot set is authenticated by `tarboot`'s own operations, the
  manifest's detached signature against the same enrolled roots and
  revocation list, and the anti-rollback floor is the TPM counter
  `tarboot` reads. **Gap:** only the benchmark and the tests construct
  one (searched for `PlatformTrainAuthority(`); no process runs the
  update service, as above.
- At 2714 (AH-040, landed at 2712), §29.3 step 3 ("masks interrupts, parks
  secondary CPUs, and jumps through a reserved trampoline into the new
  kernel"): the hosted machine has the jump,
  `HostedMachine.enterKernel(blockAddress:quiesceStarted:)`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SoftReboot.swift:117`).
  It is refused unless the calling CPU has interrupts masked, every other
  CPU is parked, stopped or offline and memory is not in self-refresh;
  memory, the counter and an armed watchdog carry over, no reset is
  indicated, and the next machine on the same `HostedResetDomain` reads
  the entry once (`takeKernelEntry`, `:56`). `HostedSoftRebootHardware`
  has the four members of `SoftRebootPlatform` that need only the machine.
  **Gap:** it does not conform to `SoftRebootPlatform`
  (`tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:48`), whose other
  members (applications, boot set, measurement, devices) "the kernel
  composition adds"; no package outside `tarwin-arch-hosted` names
  `HostedSoftRebootHardware` or `takeKernelEntry`, so `softReboot` has
  still run only against test platforms and the probe.
- UP-034 closes that gap inside `tarwin-update`: target
  `TarwinUpdateHosted`
  (`tarwin-update/Sources/TarwinUpdateHosted/HostedSoftReboot.swift`) has
  `HostedSoftRebootPlatform`, a `SoftRebootPlatform` over
  `HostedSoftRebootHardware`, the reset domain's memory, a `BootSetStore`
  and `UpdateMeasurements`, and `acceptHostedSoftReboot`, which the entered
  kernel runs on `takeKernelEntry`. `HostedSoftRebootTests` install a
  signed train with `PlatformTrainAuthority`, soft reboot a four-CPU
  machine with running secondaries and have a second machine on the same
  reset domain accept the entry (block read by `readHandoff`, boot set and
  kernel image held to the PCR 12 event, held CPUs started, the three
  seconds evaluated on the carried counter); a device that will not
  quiesce and a CPU that cannot be parked end without a jump, and a
  changed image, boot set, PCR or an out-of-window producer are refused
  on arrival. **Gap:** the lifecycle and device members are the test's
  models, the TPM and slot store are models, and the "next kernel" is the
  arrival check on a second hosted machine, not a linked kernel started
  from the placed image; step 4's "system services running" is an instant
  the test supplies.

- §29.2 at 2869 (folded at 2904): `runningSystemCallTable`
  (`tarwin-update/Sources/TarwinUpdate/RunningCallTable.swift:6`) was
  regenerated for the 176-call table, as that change's title states
  (the earlier value was not recomputed here). The file is generated by
  a tool that is run by hand, and what holds it to `CallNumbers.swift`
  is a host test (`tests/TarwinUpdateTests/RunningSystemTests.swift`),
  not the kernel build. So a change to the call table can land with the
  digest of the table before it, and a kernel built from main in that
  interval reports a digest that does not describe the table it serves;
  §29.2's comparison would then judge a train against the wrong value.
  Closed at 3578 (UP-037, folded at 3607; read, not built): the value
  is no longer a checked-in file. A build-tool plugin
  (`tarwin-update/Plugins/CallTableDigest/plugin.swift`, named by the
  `TarwinUpdate` target, `Package.swift:24`) runs
  `tarwin-call-table-digest` on `CallNumbers.swift` in every build, and
  the hasher moved to `TarwinUpdateDigest` so the tool does not depend
  on the module it generates for; `RunningCallTable.swift` is gone. A
  freestanding compile has to run the tool itself, as
  `tests/SoftRebootProbe/build.sh` does. `runningSystemCallTable` is
  read by `TarwinUpdateAuthority/RunningKernel.swift:78` and the probe
  train tool only: the gap that no kernel calls `runningSystem` stands,
  and `tessera/build/tarwin-kernel` does not compile `TarwinUpdate`.
- §29.1 folded at 3028 (UP-035, the change of 2918; read, tests not
  run). A train downloaded while another waits for its reboot no
  longer has to be refused: `PendingTrainPolicy`
  (`tarwin-update/Sources/TarwinUpdate/TrainInstall.swift:221`) is
  `.keep` by default (the install is refused with `updatePending`) and
  `.supersede` replaces the waiting train in the inactive slot;
  `applyDownloadedTrain` (`UpdateService.swift:281`) passes
  `.supersede` (`:296`). The specification does not say which of the
  two a second download gets; UP-035 records the choice. **Gap that
  stands:** `applyDownloadedTrain` has no caller outside the package's
  tests, as the rest of the update service (no update service process
  exists).
- §29.1 with §6.5 rule 4 and §30.3, folded at 3525 (UP-036, the change
  of 3037; read, tests not run). The update path's first
  `TrainTransport`: `EspTrainSource`
  (`tarwin-update/Sources/TarwinUpdate/EspBootSets.swift:860`) reads a
  slot's train (manifest, signature, boot set, its signature and the
  whole system image) as five files of `\EFI\TARWIN\TRAIN` on a FAT
  volume, and `TrainDownload.advance(…restoring:)` is the download
  recovery uses. `repairSlot`
  (`Sources/TarwinUpdate/RecoveryReinstall.swift:109`) takes a verified
  train, takes the slot out of the boot order, keeps the system volume
  only when every sector compares equal to the image's and the boot set
  only when it reads back with the manifest's digests, rewrites what
  fails and arms the slot; `restoreSlot(from:repair:)` (`:141`) is
  either operation from a completed download. **Gaps that stand:**
  - `EspTrainSource` is constructed only by the package's tests and its
    benchmark (`Sources/tarwin-update-bench/main.swift:590`); no
    recovery boot set is built that carries such a volume.
  - It is still the only transport: nothing fetches a train over the
    network stack, so §29.1's "downloads" has a source only on carried
    media.
  - UP-036 states a limit the specification does not: a FAT file is
    below 4 GiB, so a larger system image is not carried this way.
  - UP-036's rationale cites §30.3 as having recovery "fetch what it
    restores". §30.3 is one sentence ("can repair or reinstall both
    slots, erase the device after confirming the user's credential, and
    export diagnostics") and names no source for what is reinstalled;
    the decision supplies one. The citation is in a file this audit
    does not own.
  - This `repairSlot` and the one section 30 records at 3525
    (`TarwinPanicRecovery.repairSlot`) are two different repairs under
    one name: see that entry.
- Folded at 4484 (UP-040, the change of 4433; read, tests not run),
  §29.1 ("The update service downloads a train's boot set and system
  image delta"): the gap above, "It is
  still the only transport: nothing fetches a train over the network
  stack", is closed in the package. `HttpTrainSource`
  (`tarwin-update/Sources/TarwinUpdate/HttpTrainSource.swift:68`) is a
  `TrainTransport` that reads each range of a train's five objects with
  one HTTP/1.1 `GET` and a `Range` field (`read`, `:120`), delivers a
  `206` body only when its `Content-Range` starts at the offset asked
  for, allocates nothing, and reports anything else as an interruption
  the resumable download continues from; tests
  `tarwin-update/tests/TarwinUpdateTests/HttpTrainSourceTests.swift`.
  **Gaps that stand:** `TrainConnection`, the byte stream it reads
  through, has no conformer outside the tests and the benchmark
  (`Sources/tarwin-update-bench/main.swift:417`): nothing connects it
  to an `Endpoint` of the network stack, and UP-040 states that "no
  secure channel is implemented here" and that redirects are not
  followed. The specification names no protocol for the download and no
  rule on its confidentiality; the decision supplies HTTP range
  requests and leaves the channel to the update service, which does not
  exist as a program.

- **Re-read at 4842** (clause by clause, caller by caller; sources
  read; `SystemVolumeTests` and `SupersedeTests` run here with the
  suite the filter also matched, 19 tests in 3 suites passed). Paths
  are under `tarwin-update/Sources/TarwinUpdate/` unless they say
  otherwise.
  **Callers.** No kernel composition compiles or calls `TarwinUpdate`:
  no source under `tessera/build/tarwin-kernel`,
  `tessera/build/tarwin-hosted`, `tessera/build/tarwin-stage0` or
  `tessera/build/tarwin` names `TarwinUpdate`, `softReboot`,
  `installTrain` or `runningSystem`. `installTrain`
  (`TrainInstall.swift:244`), `applyDownloadedTrain`
  (`UpdateService.swift:300`), `softReboot` (`SoftReboot.swift`) and
  `activateSystemSnapshot` (`LiveActivation.swift`) are called by the
  package's tests, `tarwin-update-bench`, the fuzz harness
  (`conformance/fuzz/Sources/UpdateFuzz/`) and the soft-reboot probe;
  the recovery program calls `repairSlot`, `restoreSlot` and
  `reinstallSlot`
  (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/BothSlots.swift:147`,
  `:172`, `Slots.swift:157`). No program is "the update service" of
  §29.1.
  **§29.1, the delta's base (gap, and the specification corrected,
  TW-043).** §29.1 has the service apply "the delta to a TRFS snapshot
  in the inactive slot" and, until this sequence, did not say which
  snapshot a delta is from. `TrfsSlotVolumes.begin` appends only when
  the inactive slot's volume publishes exactly the delta's base root
  and first unused sector (`SystemVolume.swift:123`, UP-018), and
  `installTrain` otherwise refuses with `baseSnapshotMissing`
  (`TrainInstall.swift:271`–`272`). The inactive slot does not hold the
  train before the new one in general: a system that took train 1 by
  reboot runs it from B while A holds train 0, so a delta of train 2
  built on train 1 is refused in A; after activations without reboot
  (§29.2) the inactive slot holds the newest train. Against the
  paragraph §29.1 gained: (a) nothing asks for a train by the root the
  inactive slot holds: `HttpTrainSource` takes a `prefix` from its
  caller (`HttpTrainSource.swift:85`) and UP-040 leaves "the delta from
  which base" to "the publisher's layout"; `state(of:)`
  (`SystemVolume.swift:103`), which would give the root, has no caller
  in the sources; (b) `TrainDownload.advance`
  (`UpdateService.swift:172`) refuses `trainNotNewer`, `wrongSlot` and
  `stagingTooSmall` (`:210`–`:222`) after it authenticates the manifest
  and does not compare the manifest's base root with the slot, so a
  delta with another base is downloaded whole and refused at install;
  (c) the update path has no whole image: a delta with a zero base is
  accepted only onto a formatted volume (UP-003;
  `SystemVolumeTests.aWholeImageInstallsOntoAFormattedVolume`), and
  only recovery formats a slot (`RecoveryReinstall.swift:216`).
  The tests give the inactive slot the base
  (`SystemVolumeTests.swift:125`, `:185`; `SupersedeTests.swift:141`
  sends both trains to slot B); none installs two trains with a reboot
  between them.
  **Closed in `tarwin-update` at 5736 (UP-043):** (a), (b) and (c) no
  longer hold; see the fold of 5751 at the end of this section. What
  stands: no program is the update service that would call it.
  **§29.2.** `updatePath` (`UpdatePath.swift`) returns live activation
  only when the manifest's kernel flag is clear, its previous train is
  the running train, and its kernel digest and system-call table equal
  the running system's, which is "whether its kernel and LibTessera's
  system-call table differ from the previous train's". Gaps that
  stand: `LiveActivationPlatform` has no conformer outside the tests
  and the benchmark, so no system service is restarted "on the new
  snapshot"; `LiveSnapshots.bindNewProcess`
  (`LiveActivation.swift:65`) and `releaseProcess` are called by the
  benchmark and the tests alone, so no process creation binds a process
  to a snapshot and "running applications continue on the old snapshot
  until they next launch" and "retired when no process uses it" have no
  kernel user.
  **§29.3.** The order in `softReboot` is that of steps 1 to 3:
  termination and the deadline, then the boot set loaded, its digest
  and signature checked and PCR 12 extended, then `quiesceDevices`,
  `stopProcesses`, `maskInterrupts`, `parkSecondaryCPUs`,
  `prepareHandoff` and `enterKernel`. Gaps that stand:
  `SoftRebootLifecycle` and `SoftRebootDevices` conform only in the
  benchmark (`Sources/tarwin-update-bench/main.swift:868`, `:874`);
  `HostedSoftRebootPlatform`
  (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:77`) is
  constructed by the benchmark and the tests; no kernel reserves the
  memory of "loads the new boot set into reserved memory"; the linked
  kernels read the handoff without the train history
  (`tarwin-boot/Sources/TarwinBoot/HandoffReader.swift:7`, called from
  `tessera/build/tarwin-stage0/Kernel/Entry.swift:20` and
  `tarboot/soc/qemu/kernel/Main.swift:184`), so the rule of §33.4 on
  the blocks a kernel accepts is not applied where a kernel starts,
  and none reads the soft-reboot bit of Appendix A.1, which only
  `acceptHostedSoftReboot` checks (`HostedSoftReboot.swift:284`). Step
  4's target is measured by the hosted benchmark and on no reference
  device.

- Folded at 5495 (UP-041, the change of 5390; `DeviceQuiesceTests`
  run here, 9 tests passed), §29.3 step 3 ("DeviceKit quiesces every
  device"). **The statement above, "for §29.3 no DeviceKit quiesce",
  is superseded as far as the package goes.** `SoftRebootDeviceKit`
  (`tarwin-update/Sources/TarwinUpdateDevices/DeviceQuiesce.swift:104`)
  is a `SoftRebootDevices` (`Sources/TarwinUpdate/SoftReboot.swift:89`)
  over the kernel's `HardwareRegistry`: `quiesceDevices` (`:143`)
  builds the device power plane from the registry's committed
  snapshot and runs the restart transition of section 26.3 over it,
  asking the DeviceKit manager through a `DeviceManagerLink` to stop
  each device with the reason `restart`, dependents before their
  providers, within one suspend budget. A refusal, a device that does
  not answer, a registry that changed meanwhile (`:184`) or one with
  no plane fails the step, the devices already stopped are resumed,
  and `softReboot` returns `fullRebootRequired(.quiesce)`
  (`SoftReboot.swift:254`). The tables are carved from memory the
  caller pins (`SoftRebootQuiesceStorage`), so the step allocates
  nothing.
  - **Gap that stands (§29.3 step 3):** `SoftRebootDeviceKit` is
    constructed by the benchmark
    (`Sources/tarwin-update-bench/main.swift:1011`) and the tests
    alone, and `DeviceManagerLink`
    (`tarwin-power/Sources/TarwinPowerDevices/DeviceSleepDriver.swift:5`)
    has one conformer outside tests, the benchmark's `BenchManager`
    (`main.swift:978`). No kernel hands the step its registry, pins
    its storage or carries its requests to a DeviceKit manager, so no
    device is quiesced by a soft reboot on any target; the QEMU probe
    (`tests/SoftRebootProbe`) has no devices to stop.
  - Not in the specification, chosen by UP-041 and recorded here: a
    device that arrives or leaves during the quiesce fails it; every
    failure of the step leaves devices running. The second holds for
    the quiesce only. `softReboot` goes on to `stopProcesses`,
    `maskInterrupts`, `parkSecondaryCPUs` and `prepareHandoff`
    (`SoftReboot.swift:255` to `:258`), and a failure of parking,
    placement or the boot block returns `fullRebootRequired` after a
    successful quiesce, when `restoreDevices` refuses
    (`DeviceQuiesce.swift:211`, `end != .quiesced`): the full reboot
    of §29.3's last sentence then starts with every device stopped,
    every process stopped and interrupts masked. §29.3 does not say
    in what state a failed soft reboot hands over to the reboot
    through firmware; UP-041's reason for restoring devices ("which
    needs devices running to shut down in order") covers the first
    case and not this one. Open question 33.
  - Status stays Mechanism.
- Folded at 5609 (UP-042, the change of 5535; read, tests not run),
  §29.1 with §33 rule 3 (the Driver API window): the inventory a train
  is verified against can now be the DeviceKit manager's own report.
  `DeviceKitRequiredDrivers`
  (`tarwin-update/Sources/TarwinUpdateDrivers/RequiredDrivers.swift:29`)
  is a `RequiredDriverInventory` over the manager's
  `[RequiredDriverAPI]`; `admission(of:)` (`:54`) is DeviceKit's
  `admitTrainUpdate` for the train's Driver API month and lists every
  blocking driver, and a parity test holds the update's window,
  DeviceKit's and the kernel's to one answer
  (`tests/TarwinUpdateTests/RequiredDriversTests.swift`). **Gap:** no
  source outside `tarwin-update` names `TarwinUpdateDrivers`; there is
  no update service process to hold the manager's report, and
  `PlatformTrainAuthority` (UP-029) is still given its driver names by
  its caller.
- Folded at 5751 (UP-043, the change of 5736; `TrainEditionTests` run
  here, 9 tests passed), §29.1's second paragraph (TW-043), each of its
  three clauses:
  - "asks for a train by the root of the snapshot the inactive slot
    holds": `TrainDownload.advance(…holding:)`
    (`tarwin-update/Sources/TarwinUpdate/UpdateService.swift:193`)
    takes the root and tells the transport which edition its reads are
    of, `TrainTransport.ask(for:)` (`:39`) with `TrainEdition` (`:25`):
    `.delta(from:)` or `.wholeImage`. `SystemSnapshotStore`
    gained `publishedRoot(of:)` (`TrainInstall.swift:85`,
    `SystemVolume.swift:107`) to supply it. Over HTTP the delta's
    manifest, signature and delta are under `FROM-<64 hexadecimal
    digits of the root>/` below the train's prefix
    (`HttpTrainSource.swift:107`–`110`, `:198`).
  - "takes the train's whole system image when no delta from that
    snapshot is published": a manifest that ends at offset zero is an
    edition not published, and the download asks again for the whole
    image (`UpdateService.swift:236`–`246`); a slot that holds no
    snapshot is given the whole image without asking for a delta
    (`:225`–`227`). `installTrain` applies a whole image to a slot that
    holds another snapshot by taking the slot out of the boot order,
    formatting its volume and installing (`TrainInstall.swift:291`–
    `316`); `aPowerCutWhileAWholeImageReplacesASlotLeavesTheRunningSlotNextAndARetryCompletes`
    cuts power at each write.
  - "refuses a delta whose base the inactive slot does not hold before
    it downloads the delta": `.baseNotHeld` on the authenticated
    manifest, before the boot set or the delta is fetched
    (`UpdateService.swift:283`–`290`;
    `aDeltaWhoseBaseTheSlotDoesNotHoldIsRefusedBeforeItIsDownloaded`).
  - **Gap:** the caller that reads the root and passes it does not
    exist. `publishedRoot(of:)` is called by the benchmark only
    (`Sources/tarwin-update-bench/main.swift:195`), and
    `advance(…holding:)` by the benchmark and the tests; no program is
    the update service (the entry above), so on a device nothing asks.
  - Not in the specification, chosen by UP-043 and recorded here: (1) a
    whole image is refused, `.systemImageInUse`
    (`UpdateService.swift:226`, `:241`; `TrainInstall.swift:295`–`297`),
    when the inactive slot's volume is the one the running system image
    was activated from without a reboot (§29.2), because taking it
    would format the volume the system runs from; §29.1 says "takes"
    without this exception, and the device then stays on its train
    until it reboots. The case needs a publisher that has no delta
    from the train it last published a live activation for. (2) Media
    that carry a train carry the whole image only
    (`EspBootSets.swift:872`–`874`). (3) The form of the request over
    HTTP, which open question 30 asked about, is the path; the
    specification still names no download protocol.
  - UP-043 is a row of `tarwin-update/decisions.md:50` and not of
    `docs/decisions.md`, whose last update row is UP-042 (§1.4 rule 1;
    the count in the section 1 entry was made at 3717).
- Folded at 6370 (UP-044, the change of 6358; read, `ProcessStopTests`
  run: 11 passed), §29.3 step 3 ("the kernel stops every process").
  The step has an implementation of its own: the protocol
  `SoftRebootProcesses`
  (`tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:97`) and
  `SoftRebootJobStop`
  (`tarwin-update/Sources/TarwinUpdateProcesses/ProcessStop.swift:30`),
  whose `stopProcesses` (`:55`) freezes the root job through
  `tarwin-task`'s `JobFreezeController` and whose
  `resumeProcesses(releaseStop:)` (`:63`) thaws it. `softReboot` runs
  step 3 in the specification's order (`SoftReboot.swift:263`–`:265`:
  `quiesceDevices`, `stopProcesses`, `maskInterrupts`, then parking at
  `:266`). **Gaps:**
  - `SoftRebootJobStop` is constructed only by the benchmark
    (`tarwin-update/Sources/tarwin-update-bench/main.swift:1126`,
    `:1135`) and tests. `JobTable` and `JobFreezeController` are
    constructed outside tests only by that benchmark and by
    `conformance/guest/Sources/GuestCases/Limits.swift`; no kernel
    composition has a job tree to freeze, so no process of a kernel is
    stopped by this step.
  - `softReboot` returns `fullRebootRequired(.parking)`,
    `(.placement)` or `(.bootBlock)` after the stop without calling
    `resumeProcesses` (`:266`–`:275`); UP-044 leaves the resume to the
    caller, and the only callers of `resumeProcesses` are the
    benchmark (`main.swift:1142`) and tests. Which component resumes
    the processes for the shutdown in order is open question 33.
- UP-043 is now a row of `docs/decisions.md` (`:1549` at 6370), as is
  UP-044 (`:1550`); the sentence above that it is only in
  `tarwin-update/decisions.md` is superseded. Every row of
  `tarwin-update/decisions.md` is in the central file (compared by
  script).

- Folded at 7069 (UP-045, the change of 6867; read, the probe and
  tests not run), §29.3 step 3 ("jumps through a reserved trampoline
  into the new kernel with a boot information block equivalent to
  `tarboot`'s") with §33 rule 4. What the entered kernel checks before
  it trusts its entry is now one allocation-free function,
  `acceptSoftReboot`
  (`tarwin-update/Sources/TarwinUpdateAuthority/SoftRebootArrival.swift:61`),
  over the machine's memory as that kernel reads it
  (`SoftRebootPhysicalMemory`, `:12`): it reads the block with the
  train window, requires the soft-reboot flag, holds the boot set in
  memory to the event log's last PCR 12 event and the log's replay to
  the TPM's PCR 12, and holds the image at the kernel's address to the
  boot set's `kernel` member; each refusal is a case of
  `SoftRebootArrivalRefusal` (`:18`). The hosted arrival
  (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:264`) and the
  QEMU probe's new kernel (`tests/SoftRebootProbe/New.swift:30`) call
  it in place of the two copies there were. The row is in both
  `tarwin-update/decisions.md` and `docs/decisions.md`.
  - UP-045 decides what §29.3 leaves open (the section says how the
    new kernel is entered and nothing about what makes the block
    trustworthy). Not a defect of the specification: step 2 already
    has PCR 12 extended with the boot set's hash, which is what the
    check holds the entry to.
  - **Gap that stands.** Those are its only two callers. No module of
    `tarwin-update` is in the linked kernel's list
    (`tessera/build/tarwin-kernel/build-kernel.sh`), and the
    composition's entry does not ask whether its block came from a
    soft reboot: no linked kernel is the new kernel of §29.3, as no
    linked kernel is the old one (the entries above).

- Folded at 7431 (UP-046, the change of 7425; read, tests run), §29.2
  ("system services restart on the new snapshot, new processes start
  from it, and running applications continue on the old snapshot until
  they next launch. The old snapshot is retired when no process uses
  it") with §6.4 rule 3 (PCR 11). `LiveActivationPlatform` has a
  conformer in a package source for the first time:
  `LiveSystemImages`
  (`tarwin-update/Sources/TarwinUpdateLive/LiveSystemImages.swift:60`),
  the system snapshots a running system has mounted, over the two
  slots' TRFS volumes.
  - `mountMeasured` (`:162`) finds the volume whose anchor publishes
    the root, the inactive slot's first, opens a second read-only
    mount pinned to that root through TRFS's `mountSystem`
    (`trfs/Sources/TRFS/SnapshotVolume.swift:229`), whose measure step
    extends PCR 11 through `SystemRootMeasurement` (`:16`; the
    kernel's `UpdateMeasurements` conforms, `:21`). A root no volume
    publishes, or a full table, is `absent` with nothing measured; a
    mount that fails after the measurement was asked for is `failed`.
    A root mounted already is measured again and shares the mount
    (`holds`).
  - `restartServices` (`:205`) hands the snapshot table to a
    `SystemServiceManager` (`:45`) and unmounts every root the
    restart reported as left, whether or not all services came back;
    `releaseProcess` (`:144`) unmounts the snapshot a process's exit
    left without a user; `adoptBootSnapshot` (`:122`) takes over the
    snapshot the kernel mounted at boot.
  - Storage is seventeen caller-provided pages, nothing allocates, and
    the benchmark is in the same change (`tarwin-update-bench`,
    "live snapshot mount and unmount", `main.swift:1200`).
  - Run here: `LiveSystemImagesTests` (9 tests passed): a train served
    beside the one applications still run from, two trains activated
    one after another on one volume, the refusals with nothing
    measured, a failed measurement and services that do not come back
    each needing a reboot.
  - UP-046 decides what §29.2 leaves open: where the new snapshot is
    found, how two snapshots of one volume are served at once, and
    that "retired" is unmounting (a TRFS volume only appends, so the
    space returns when the slot is next formatted). No contradiction
    with the specification was found and its text is unchanged.
  - **Gaps that stand.** `SystemServiceManager` has no conformer
    outside the tests and the benchmark (`BenchServices`,
    `ModelServices`), and nothing outside them constructs a
    `LiveSystemImages`: no service manager restarts a service, and no
    process creation calls `LiveSnapshots.bindNewProcess`, so the
    sentence of the 4842 re-read above that `LiveActivationPlatform`
    "has no conformer outside the tests and the benchmark" now reads:
    it has one, which nothing composes. No module of `tarwin-update`
    is in the linked kernel's list. The initializer's comment asks
    page-aligned storage and its guard accepts any 8-byte aligned
    address (`:79`, `:85`). In the table of "Boundary protocols",
    `LiveActivationPlatform` moves from the last column to "in a
    kernel or package source"; the table was not made again. The
    section stays Mechanism.

- Folded at 7798 (UP-047, the change of 7770; read, tests run), §29.3
  step 2 ("loads the new boot set into reserved memory, verifies it")
  and step 3 ("jumps through a reserved trampoline into the new
  kernel") with §7.5 and §7.6. Until this change the package verified
  the boot set (`PlatformTrainAuthority`, UP-029) and left its kernel
  image to `tarboot`, which a soft reboot does not run.
  - `admitSoftRebootKernel`
    (`tarwin-update/Sources/TarwinUpdateAuthority/SoftRebootKernel.swift:89`)
    admits the `kernel` member of the reserved copy with the checks
    of `tarboot`'s `installMeasuredKernel`, in its order: a kernel
    ELF for the running machine with an entry and loader records,
    built for the boot set's train and not expired, needing no CPU
    feature or vector scale the machine lacks, and signed by a signer
    of the class that signed the boot set
    (`PlatformTrainAuthority.kernelImageAdmitted`,
    `PlatformTrainAuthority.swift:225`). Each refusal is a case of
    `SoftRebootKernelRefusal` (`:14`).
  - `placeSoftRebootKernel` (`:164`) draws the physical base from the
    aligned positions of the layout's kernel space and the virtual
    base from `tarboot`'s `KernelPositions` (the 2^18 positions of
    §7.6), each from its own entropy word, zeroes the range and has
    `tarboot`'s `installKernelImage` stage the segments and apply the
    relative relocations (§7.5). It refuses a boot set other than the
    copy the admission was made in.
  - `installedKernelCodeMatches` (`:207`) is the entered kernel's
    check of an installed image: every executable segment at its
    place equals the boot set's kernel file. `acceptSoftReboot`
    takes it with `installedMachine`
    (`SoftRebootArrival.swift:72`, `:109`); without it the check of
    UP-045 (the member's bytes at the kernel's address) is unchanged.
  - Nothing allocates, and the benchmark is in the same change
    (`tarwin-update-bench`, `main.swift:1309` to `:1340`: admitted,
    installed, code held to the boot set).
  - Run here: `SoftRebootKernelTests` (7 tests passed, one of them
    for each of the three architectures): the placed image equals
    what `tarboot` installs, placement follows the two entropy words,
    and a kernel of another train, architecture or shape, one needing
    a feature the machine lacks, and one signed by another class or
    changed after signing are each refused.
  - **Specification corrected (TW-049).** §7.5 had the relative
    relocations "applied by `tarboot`" and §7.6 had `tarboot` choose
    the virtual base and the physical placement; §29.3 has no
    `tarboot`, said "verifies it" of the boot set and named no one
    who admits, relocates or places the kernel image. §7.5, §7.6 and
    steps 2 and 3 of §29.3 now give all of it to the running kernel,
    as UP-047 implements it.
  - **Gaps that stand.** The three functions have no caller outside
    `SoftRebootKernelTests.swift` and the benchmark. Both
    `SoftRebootPlatform` conformers still place the member's file
    bytes unrelocated and draw no virtual base from
    `KernelPositions`: `HostedSoftRebootPlatform.prepareHandoff`
    (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:185`, with a
    `kernelVirtual` of its own formula at `:196`) and the QEMU
    probe's old kernel (`tests/SoftRebootProbe/Old.swift:121`); so
    neither soft reboot that runs anywhere admits its kernel image,
    and neither passes `installedMachine` on arrival. `softReboot`
    (`Sources/TarwinUpdate/SoftReboot.swift`) is in a module that
    cannot name `TarwinUpdateAuthority`, so the composition that
    conforms to `SoftRebootPlatform` has to call them, and none
    exists outside those two. UP-047 is a row of
    `tarwin-update/decisions.md` only, not of `docs/decisions.md`
    (UP-045 and UP-046 are in both). No module of `tarwin-update` is
    in the linked kernel's list. The section stays Mechanism.

- Folded at 8240 (UP-048, the change of 8166; read, tests run), §29.3
  step 3 with §26.3 (a reboot through firmware is a shutdown in
  order). The two gaps recorded above under UP-041 and UP-044 (a
  failure of parking, placement or the boot block handed over with
  devices quiesced, processes stopped and interrupts masked, and the
  resume left to a caller that did not exist) are closed in the
  sequence itself.
  - `softReboot` undoes step 3 in the reverse of its order before it
    returns (`undoStop`,
    `tarwin-update/Sources/TarwinUpdate/SoftReboot.swift:319` to
    `:328`): `releaseSecondaryCPUs`, `unmaskInterrupts`,
    `resumeProcesses`, `resumeDevices`, then `unloadBootSet`. Devices
    come after processes because the DeviceKit manager is a process;
    they are asked even when a process stays stopped. A quiesce that
    fails has stopped nothing else, so only `resumeDevices` is called
    (`:291` to `:295`). A failure before step 3 (measurement, slot
    selection) now also frees the reserved memory (`:278`, `:285`).
  - The outcome is `fullRebootRequired` when processes and devices
    run again and the new `resetRequired` (`:162`) when one stays
    stopped: the shutdown in order cannot complete and the machine is
    reset as it stands.
  - `SoftRebootDeviceKit.resumeDevices`
    (`Sources/TarwinUpdateDevices/DeviceQuiesce.swift:226`, the former
    `restoreDevices`) after a full quiesce asks the manager to resume
    each device with reason `restart`, a device before those that
    depend on it; a device that does not answer leaves it and its
    dependents stopped and is asked again by the next call.
    `SoftRebootJobStop.resumeProcesses`
    (`Sources/TarwinUpdateProcesses/ProcessStop.swift:73`) thaws the
    root job through the scheduler's `SoftRebootThreadRelease` (`:23`).
    `HostedSoftRebootPlatform` restores the interrupt state its first
    mask found and releases the CPUs it parked
    (`Sources/TarwinUpdateHosted/HostedSoftReboot.swift:185` to `:191`).
  - Run here: `SoftRebootTests` (11, among them
    `aFailureAfterTheStopUndoesStepThreeInReverse`,
    `aQuiesceThatFailsAsksOnlyTheDevicesBack`,
    `aStopThatCannotBeUndoneAsksForAResetOfTheMachineAsItStands`),
    `DeviceQuiesceTests` (10), `ProcessStopTests` (12) and
    `HostedSoftRebootTests` (6): 39 passed. Not run:
    `tests/SoftRebootProbe`, whose old kernel now parks its second
    processor, releases it and restores interrupts on the three
    instruction sets (`Old.swift:343` to `:349`); it has no processes
    or devices to resume (`:120` to `:127` return true).
  - Not in the specification, chosen by UP-048: all of the above.
    §29.3 still names no failure of step 3; open question 33 is
    updated with the choice. Nothing in the specification contradicts
    it, so no text was changed.
  - **Standing.** No source outside `tarwin-update` matches
    `resetRequired` or conforms to `SoftRebootThreadRelease`
    (searched every package): no scheduler gives a stopped thread
    back, and nothing acts on either outcome by starting the shutdown
    of §26.3 or resetting the machine. `softReboot` is still called
    only by the tests and the QEMU probe. UP-047 is now a row of
    `docs/decisions.md` (`:1633` at 8240), as is UP-048 (`:1634`); the
    sentence above that UP-047 is only in `tarwin-update/decisions.md`
    is superseded. The section stays Mechanism.

### §30 Panics, watchdogs and recovery — Partial

- Package `tarwin-panic` (depends on kcore only; host tests
  `tarwin-panic/tests/TarwinPanicTests`, freestanding gate
  `tarwin-panic/check-embedded.sh`).
- §30.1: causes `tarwin-panic/Sources/TarwinPanic/PanicCause.swift`; stop
  other CPUs, write the record, reboot `PanicCoordinator.swift`
  (`PanicState`, `PanicPlatform`); capture area `CaptureArea.swift`. Earlier
  pieces remain in `tarwin-trace/Sources/TarwinTrace/Diagnostics.swift:48`
  and `PanicOrchestration.swift`.
- §30.2 rule 1: servicing policy `Watchdog.swift` (`WatchdogServicer` over
  `PlatformWatchdog`); drivers in the same package for the
  chipset watchdog through ACPI WDAT (`ChipsetWatchdog.swift`), the Arm
  generic watchdog (`GenericWatchdog.swift`; also
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/GenericWatchdog.swift`)
  and an SoC's (`SoCWatchdog.swift`, DesignWare APB).
  Rule 2: soft and hard detectors with the 10 s and 20 s thresholds
  `Lockup.swift` (`LockupDetector`); classification also in
  `tarwin-time/Sources/TarwinTime/Counters.swift:72`. Rule 3: the kernel
  side of system-critical services (registration by the supervisor, loss,
  restart failure panics) `CriticalServices.swift`.
- §30.3: the recovery session's rules (repair, reinstall, erase only after
  the credential is confirmed, what may be exported) `Recovery.swift`.
- **Gaps:** nothing implements `PanicPlatform` or drives `WatchdogServicer`
  and `LockupDetector` from a timer, NMI or pseudo-NMI: no package outside
  `tarwin-panic` imports it and the linked kernel halts on every fault
  instead of panicking (§30.1 "stops other CPUs, writes the panic record
  … and reboots"). §30.2 rule 1: the watchdog drivers have run only
  against host models. Rule 3: no `tessera.init`. §30.3: there is no
  recovery boot set (see §6); `Recovery.swift` is its policy, not an image
  that can "repair or reinstall both slots". Since 2641 "reinstall" has
  its mechanism, `reinstallSlot` in `tarwin-update` (UP-032, §6); "repair"
  has none, and `Recovery.swift`'s session does not call `reinstallSlot`
  (`tarwin-panic/Package.swift` depends on `kcore` only).
- At 2445: `tarwin-panic/tests/LivePanicProbe/run.sh` boots the package,
  kcore and the §28.4 record writer as Embedded Swift on QEMU's four-CPU
  `sbsa-ref` machine and runs §30.1 and §30.2 across four boots: watchdog
  servicing, a hard lockup found by a neighbour's timer interrupt, the
  stalled CPU stopped by pseudo-NMI, the record validated in RAM after the
  warm reset, a soft lockup, and a watchdog reset. This narrows the gap
  above to composition: the detectors and `PanicPlatform` are driven by the
  probe's own timer and interrupt code on aarch64 only, not by the linked
  kernel, and there is no x64 or rv64 run. Not rerun here.
- At 2499 the probe runs five boots and every panic in it goes through
  the `TarwinPanicEntry` entries, the probe defining the fourteen
  `tarwin_panic_platform_*` symbols
  (`tarwin-panic/tests/LivePanicProbe/Probe.swift`). The added boot
  overruns a buffer in a frame compiled with the stack protector
  (`ProtectedFrame.swift`): `__stack_chk_fail` reaches
  `tarwin_stack_check_failed` and the record carries `TARWIN-P0003`
  (§25.2, §30.1, TW-028) with the panicking CPU's own registers and
  backtrace. Rerun here at 2501 (`run.sh`, QEMU `sbsa-ref`, four CPUs):
  passed, printing the hard lockup found at 20,006 ms, the soft lockup at
  10,002 ms, the stack-guard panic and the watchdog reset 30,134 ms after
  the last service. The gap of the 2487 entry below is unchanged: at 2501
  the only definitions of `tarwin_panic_platform_*` are the probe's and
  the host tests' (`tests/TarwinPanicEntryTests/Support.swift`), and
  `build-kernel.sh` still lists neither panic module. The probe is aarch64
  only, and its stack guard is drawn from the counter, not from an entropy
  source (the package README, "Not established here").

- At 2451: the hosted machine has the two halves a panic needs from a
  platform, `requestStop(excluding:)` and `forceStop(_:)`
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Machine.swift:654`,
  AH-014), and a hardware watchdog with the member shapes of
  `PlatformWatchdog` (`Watchdog.swift`, AH-015). It does not conform to
  `PanicPlatform`; nothing joins it to `PanicCoordinator` yet.
- At 2475: **Gap** (§30.2 rule 1, the chipset watchdog). A firmware
  WDAT whose timer period times its maximum count, in nanoseconds, does
  not fit 64 bits is accepted by `ChipsetWatchdog.make`
  (`tarwin-panic/Sources/TarwinPanic/ChipsetWatchdog.swift:105`; the check
  at `:132` is only that both are nonzero), and
  `maximumTimeoutNanoseconds` (`:258`) then multiplies them with trapping
  arithmetic; `WatchdogServicer` reads it (`Watchdog.swift:90`). Lines
  and finding rechecked at 2493. Found by
  the `panic` target of `conformance/fuzz` (its README, "Open findings")
  and confirmed here by reading the three lines.
- At 2487: `TarwinPanicEntry`
  (`tarwin-panic/Sources/TarwinPanicEntry/PanicEntry.swift`) is the one
  panic instance meant for a kernel image: it defines
  `tarwin_stack_check_failed` (`:328`) and `tarwin_panic_stop` (`:344`)
  over `PanicCoordinator` and reaches the machine through
  `tarwin_panic_platform_*` symbols "which the kernel composition
  defines". **Gap:** the composition does not: no source outside
  `tarwin-panic` defines a `tarwin_panic_platform_*` symbol,
  `build-kernel.sh` compiles neither `TarwinPanic` nor `TarwinPanicEntry`,
  and the linked kernel's stack-check failure is still its own
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:254`).
  The first gap of this section stands.
- At 2466: the hosted machine resets (`reset(_:)`,
  `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/Reset.swift:148`,
  AH-019); a `HostedResetDomain` (`:37`) keeps a reserved memory region
  across a warm reset and zeroes it on a cold one, which is where §30.1's
  panic record would survive; `HostedPanicHardware` (`:186`, AH-020) has
  the members of `PanicPlatform` that need only the machine. **Gap:**
  neither type is named outside `tarwin-arch-hosted`, so the statement
  above stands: no hosted kernel panics through `PanicCoordinator`.
- At 2538 (decisions PN-035, PN-036): `tarwin-panic/tests/HostedPanic`, a
  package of its own, composes the panic sequence, the lockup detector and
  the watchdog servicer with the hosted machine, the §28.4 record writer
  and the §6.5 slot selector. Its five tests cover §30.2 items 1 and 2 and
  §30.1 on that machine: a hard lockup found by another CPU and recorded
  across the reset, a soft lockup found by the CPU's own timer, a kernel
  that stops scheduling reset by the watchdog, two CPUs failing at once
  leaving one record, and repeated panics on an unconfirmed slot falling
  back to the other slot
  (`tests/HostedPanic/Tests/HostedPanicTests/HostedPanicTests.swift:53`,
  `:93`, `:118`, `:141`, `:180`). So both hosted types are now named
  outside `tarwin-arch-hosted`, by a test composition; the hosted kernel
  (`tessera/build/tarwin-hosted`) still does not panic through
  `PanicCoordinator`. A Watchdog Action Table whose longest timeout does
  not fit 64 bits of nanoseconds is refused
  (`Sources/TarwinPanic/ChipsetWatchdog.swift`, `unrepresentableRange`).
  Not run for this audit.
- Re-read clause by clause at 2604; nothing has moved since 2538. No
  source outside `tarwin-panic` defines a `tarwin_panic_platform_*`
  symbol, `build-kernel.sh` names no panic module, and the linked
  kernel's stack-check failure is still its own halt
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:297`),
  now also on the placed stacks of the memory stage. The only importers
  of `TarwinPanic` outside its package are the fuzz target and the
  diagnostic sites of `tarwin-trace/observe`. Every gap above stands:
  §30.1 (no panic in a kernel), §30.2 rules 1 to 3 (no watchdog serviced,
  no lockup detector driven, no `tessera.init`), §30.3 (no recovery boot
  set).
- At 2620 (landed at 2607), §30.1 with §28.4: the live probe's panic
  record now takes its log tail and trace tail from the kernel log ring
  and the per-CPU trace rings, and the second boot checks them (the
  boot's entry, the panic's diagnostic report and the cause in the log;
  each CPU's events backwards from the panic in the trace;
  `tarwin-panic/README.md:56` to `:70`). The README's "Not established
  here" (`:116`) still says the log tail is only the encoded cause and
  that there is no trace tail; that paragraph is out of date with the
  steps above it. The probe remains an aarch64 test composition; the
  gaps of the 2604 re-read stand.

- After 2607 (decision PN-039): what a composition's `publish` and
  `writeRecord` do with the capture area, the kernel log and the trace
  rings is one module, `tarwin-panic/record` (`TarwinPanicRecord`:
  `reportPanicCause`, `writePanicRecord`), instead of code inside each
  composition. The live probe and the hosted test kernel call it; its own
  tests (`record/Tests/TarwinPanicRecordTests`) cover the record's
  contents, full rings and small regions, and `record/check-embedded.sh`
  compiles it in no-allocation Embedded Swift for the three targets.
  **Gap:** it is not run through `tarwin-kernel-check` (the `tarwin-trace`
  functions it calls declare no context), and the linked kernel still
  defines no `tarwin_panic_platform_*`.

- At 2660 (PN-040), §30.1 and §30.2 rule 1: the live panic probe also
  runs on x64 (QEMU `q35`): the forced stop is the local APIC's NMI and
  the watchdog is the chipset's TCO timer, driven through a Watchdog
  Action Table. `tarwin-panic/README.md` ("Not established here") states
  the limits: the table is the probe's own, written as a firmware would,
  because the probe is that machine's firmware; there is no rv64 run;
  nothing ran on hardware. Not rerun here at 2679. The section's gaps
  stand: the linked kernel defines no `tarwin_panic_platform_*`.

- §30.1 at 2903 (PN-042, PN-043, folded at 2904): the nested package
  `tarwin-panic/faults` (`TarwinPanicFaults`) turns a port's saved
  kernel fault into the panic's cause and capture, reading the trap
  frame by the three ports' published offsets
  (`tarwin-panic/faults/Sources/TarwinPanicFaults/FaultFrame.swift`,
  `Aarch64.swift`, `X64.swift`, `Rv64.swift`). **Gap that stands:** no
  source outside the package names the module; the linked kernel still
  halts on any exception (Overall 1) until its composition lands
  (request #3537, in review at 2904, is titled as that composition and
  was not read).
- **§30.1 composed in the linked kernel at 2983** (request #3537; read
  at 3028; decisions IM-011 to IM-025 of
  `tessera/build/tarwin-kernel`). This closes the gap the entries above
  repeat ("the linked kernel defines no `tarwin_panic_platform_*`",
  "the linked kernel halts on every fault"):
  - `build-kernel.sh:100` and `:101` compile `TarwinPanic` and
    `TarwinPanicEntry` into the image, and
    `tessera/build/tarwin-kernel/Sources/TarwinKernel/Panic.swift`
    defines the fourteen `tarwin_panic_platform_*` symbols (`:155` to
    `:322`). `establishPanicPath` (`:74`) is called once the memory
    stage is reached (`Bootstrap.swift:258`); from then a kernel-mode
    exception on any of the three ports ends in `panicOnKernelFault`
    (`ArchAarch64.swift:245`, `ArchX64.swift:249`, `ArchRv64.swift:162`),
    which calls `tarwinPanic(.kernelFault(…))` (`Panic.swift:329`), and
    the end of the bootstrap is an assertion panic instead of a halt
    (`Bootstrap.swift:316`).
  - Read against §30.1 ("A panic stops other CPUs, writes the panic
    record (section 28.4), and reboots") and §28.4 item 2: the record
    is written into the memory map's panic-record extent through the
    direct map (`write_record`, `Panic.swift:289`) and the machine is
    reset through the port (`reset`, `:319`). **Gaps that stand in the
    composition**, each stated by its README ("What is not composed
    yet"): no other CPU is stopped (`request_stop` and `force_stop` are
    empty: the composition runs one processor, so the record holds one
    CPU's registers, not "registers of every CPU"); no watchdog exists
    to extend (`extend_watchdog` is empty; §30.2 has nothing armed);
    the record's log tail is the published cause only and its trace
    tail is empty, so "the tail of the kernel log and trace" is not in
    it; the record goes to RAM only, never "to the firmware's
    persistent error store"; no kernel dump is written (§28.4 item 3,
    `write_kernel_dump` returns false); on x64 the reset is not made
    through the ACPI reset register and the record's time is zero where
    CPUID gives no TSC frequency. Of the causes §30.1 lists, a kernel
    fault and the bootstrap's closing assertion reach `tarwinPanic`;
    the others (lock-order cycle, tagging, allocator, stack protector,
    loss of a system-critical process) have no composed source, as
    their subsystems are not composed. "the logger service collects it
    at the next boot": the next boot finds the record
    (`Bootstrap.swift:286` to `:292` reads it to decide the probe); no
    logger service exists.
  - Evidence: read, not run here. The panic boot check
    (`tessera/build/tarwin-kernel/boot-check.sh <arch> <directory> -
    panic`, over a kernel built with `TARWIN_KERNEL_FAULT_PROBE=1`) is
    the run that shows this path; this audit started it for aarch64 at
    3564 and had no result when the entry was written, the machine's
    compile queue being full. The README of `tessera/build/tarwin-kernel`
    (`:25` to `:29`) says what the check passes on: the kernel faulted,
    panicked, wrote its record and reset through firmware, and the next
    boot found the record. This entry does not claim that result as
    its own.
  - Overall item 1's "any exception halts" and item 4's list (no
    `TarwinPanic` in the module list) are superseded by this for the
    panic path; item 4's other modules (`TarwinUpdate`, `TarwinObserve`,
    `TarwinObserveSites`, `TarwinPowerCalls`, `TarwinProbeEntries`,
    `TarwinFirmware`, `TRFSBlock`, `TRFSCpuAes`) were looked for in
    the module list (`build-kernel.sh:96`, 46 modules) at 3028 and are
    still absent, so item 4 stands for sections 29, 27.3, 28.2, 19.1
    and 20.3.
- **§30.3 has operations since 3081** (PN-044 to PN-048, package
  `tarwin-panic/recovery`, module `TarwinPanicRecovery`; folded at 3525;
  read, tests not run). Until then the section had rules
  (`RecoverySession`) and one mechanism (`tarwin-update`'s
  `reinstallSlot`). Clause by clause against "can repair or reinstall
  both slots, erase the device after confirming the user's credential,
  and export diagnostics":
  - "repair": `repairSlot`
    (`recovery/Sources/TarwinPanicRecovery/Slots.swift:61`) reads the
    slot's boot set back, has the device's verifier authenticate it,
    holds its security version to the anti-rollback floor, then reads
    the whole system image under the root the boot set signs
    (`Scrub.swift`: every directory entry, every page of every file,
    every link target) and only then writes protected slot state: the
    slot active, unconfirmed, with a full set of tries, every write
    read back (PN-045, PN-046).
  - "reinstall": `reinstallSlot` (`Slots.swift`) runs
    `TarwinUpdate.reinstallSlot` under the session, refuses in the
    middle of an erase and reports the result to the session.
  - "erase the device after confirming the user's credential":
    `eraseDevice` (`Erase.swift`) gives the credential to the secure
    element and nowhere else, then runs the session's steps in order,
    keys first; a failed step stops there and `continueErase` retries
    it (PN-047).
  - "export diagnostics": `exportDiagnostics` (`Export.swift`) streams
    each permitted artifact with the SHA-256 of what was sent, one
    failure not costing the others, and leaves the panic record for
    the next normal boot's logger service (PN-048, §28.4).
  **Gaps that stand:**
  - Nothing outside the package's tests and its benchmark
    (`recovery/Sources/tarwin-recovery-bench`) names the module. The
    device-specific parts are protocols (`EraseDevice`,
    `DiagnosticSource`, `DiagnosticSink`, `SlotSystemInspector`) with
    test conformers only, and there is still no recovery boot set, no
    program in one, and no way a user's credential reaches a recovery
    kernel (no input or display path is composed).
  - Two repairs carry one name and are not joined. This `repairSlot`
    needs no train: it verifies in place and refuses a damaged slot,
    which "has to be reinstalled". `TarwinUpdate.repairSlot`
    (`tarwin-update/Sources/TarwinUpdate/RecoveryReinstall.swift:109`,
    UP-036, landed at 3037; section 29) takes a train from carried
    media, compares every sector and rewrites what differs. No source
    of `TarwinPanicRecovery` names `EspTrainSource`, `TrainDownload`,
    `restoreSlot` or the update package's `repairSlot`, so the
    train-based repair and the reinstall from carried media run
    outside the session's rules: `restoreSlot(from:repair:)` checks
    that the boot is recovery and the download complete, not that no
    erase is in progress, and reports nothing to the session. Which of
    the two "repair" of §30.3 means is not stated by the specification;
    each decision (PN-045, UP-036) gives its own reading.
  - "both slots": each operation takes one slot; nothing iterates the
    two or decides the order, which is left to the absent recovery
    program.
- §30.3 at 3683 (PN-049, folded at 3717; read, tests not run). The
  second gap above ("Two repairs carry one name and are not joined") is
  closed for the session's rules: `restoreSlot`
  (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/Restore.swift:43`
  from a completed download, `:88` fetching through a `TrainTransport`)
  runs `TarwinUpdate.restoreSlot` under the recovery session. It refuses
  in the middle of an erase before anything is fetched, refuses an
  incomplete download and a train begun or held for the other slot
  before any write, rebuilds unreadable slot state as a reinstallation
  does (PN-046), and reports a completed restoration to the session as
  a reinstallation. `repair: true` keeps what the slot already holds of
  the train (`TarwinUpdate.repairSlot`), `false` writes everything.
  Tests `recovery/Tests/TarwinPanicRecoveryTests/RestoreTests.swift`;
  the benchmark restores slots of growing size
  (`recovery/Sources/tarwin-recovery-bench/main.swift:305`). **Gaps
  that stand:** the first and third above (no recovery boot set or
  program, protocols with test conformers only, one slot a call), and
  the two operations still share the word: `repairSlot` verifies in
  place and needs no train, `restoreSlot(repair: true)` rewrites from
  one; the specification does not say which "repair" is.
- The change of 3088 (`tarwin-panic/README.md`) restates, in the
  package's own words, what the entry on the composed panic path above
  records; read at 3525, no difference found.
- Folded at 4111 (PN-050, the change of 3985; read, tests not run),
  §30.3: the gap "both slots" above is closed in the package.
  `recoverSlots`
  (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/BothSlots.swift:125`)
  recovers both slots as one resumable operation, the active slot last,
  repairing first and restoring from the train what repair refuses, and
  one slot's failure does not stop the other's. **Gap that stands:** it
  has no caller outside its package's tests; the recovery program that
  would run it is still absent.
- Folded at 4484 (PN-051 and PN-052, the change of 4444; read, the
  probe and the tests not run).
  - §30.3 ("export diagnostics"): `BootDiagnosticSource`
    (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/BootDiagnostics.swift:47`)
    is a `DiagnosticSource` over the boot information block of Appendix
    A.1: the panic record from the block's panic-record address, taken
    only inside a memory-map entry of that type and exported only when
    a committed record validates there, and the measurement log from
    the block's event-log extent; the recovery log and the kernel dump
    are byte sources the composition supplies. Tests
    `recovery/Tests/TarwinPanicRecoveryTests/BootDiagnosticsTests.swift`.
    **Gap that stands:** `DiagnosticMemory`, the read of physical
    memory it works over, has no conformer outside the tests and the
    benchmark (`Sources/tarwin-recovery-bench/main.swift:512`), and no
    recovery program constructs the source.
  - §30.2 (the watchdog): the live probe now asks each machine's
    watchdog driver for the previous boot's reset indication on every
    boot and holds the answer to what the machine keeps
    (`tarwin-panic/tests/LivePanicProbe/Probe.swift:583`): yes on q35
    and on rv64 `virt`, no on aarch64 sbsa-ref
    (`watchdogKeepsResetIndication`, `x64/Machine.swift:73`,
    `rv64/Machine.swift:163`, `aarch64/Machine.swift:67`). So on the
    aarch64 machine a boot that followed a watchdog reset cannot be
    told from a cold boot by the driver; PN-051 states it as a property
    of that machine's reset domain.

- Folded at 4705 (PN-053, the change of 4639; read, tests not run),
  §30.3 ("can repair or reinstall both slots, erase the device after
  confirming the user's credential, and export diagnostics"):
  `RecoveryProgram`
  (`tarwin-panic/recovery/Sources/TarwinPanicRecovery/Program.swift:62`)
  is what a recovery kernel runs. It serves a host over a `RecoveryLink`
  (`Link.swift:30`, an ordered byte stream) with six requests and no
  others (`status`, `recover`, `erase`, `continueErase`, `export`,
  `restart`), in frames with a CRC-32C; the host supplies train bytes,
  which go through `restoreSlot`'s authentication unchanged, and
  receives the artifacts, and `restart` is refused while an erase step
  is pending (`serve`, `:168`). The specification does not say how the
  recovery boot set is asked; the protocol is PN-053's choice, recorded
  in `tarwin-panic/decisions.md` and not in `docs/decisions.md` (§1.4
  rule 1). **Gaps that stand:** `RecoveryMachine` (`Program.swift:14`)
  and `RecoveryLink` have no conformer outside the tests and the
  benchmark (`Sources/tarwin-recovery-bench/Link.swift:15`, `:118`), no
  USB function or serial driver carries the link, no host tool speaks
  it, and no recovery boot set is built that runs the program.

- Re-read clause by clause, caller by caller, at 4943 (last at 2604;
  sources only, searched in every package and in `tessera/build`, not
  in tests, probes, the fuzz targets or `conformance/`; nothing run
  here). The specification's text of §30.1 and §30.2 rule 3 changed in
  this round (TW-044, see Corrections); quotations in the entries above
  are of the text before it.
  - §30.1, the causes, one by one, by who raises them in the linked
    kernel (`tessera/build/tarwin-kernel`, the one image that panics
    through `PanicCoordinator`):
    - "an unexpected kernel fault": `panicOnKernelFault`
      (`Sources/TarwinKernel/Panic.swift:326`), from the three ports'
      dispatch. Composed.
    - "a failed internal assertion": one site, the end of the bootstrap
      (`Bootstrap.swift:316`). No package's assertion reaches
      `tarwinPanic`: the only callers of it outside `tarwin-panic` are
      those two lines.
    - "the kernel's stack protector (`TARWIN-P0003`)": composed since
      the 3633 re-read of §25 (`Sources/TarwinKernelAsm/Platform.S:89`,
      `:173`, `:257` enter `tarwin_stack_check_failed`). The 3028 entry
      above, which lists the stack protector among the causes with "no
      composed source", is out of date on that one cause.
    - "a lock-order cycle on debug images": `enterOrPanic`
      (`tarwin-sync/Sources/TarwinSync/LockOrder.swift:218`) hands the
      cycle to a `report` closure "so the composition can write the
      `TARWIN-P0004` panic record before the trap". **Gap:** no source
      passes a `report`, and the image is built as `.release`
      (`Panic.swift:134`); no debug image is built.
    - "memory corruption detected by tagging, the allocator": no source
      outside `tarwin-panic` constructs `.tagCheck` or
      `.allocatorCorruption` of `PanicCause`
      (`tarwin-panic/Sources/TarwinPanic/PanicCause.swift:58`, `:60`);
      a tag-check fault is routed as a user fault by the aarch64 port
      and the page-fault entry, and the kernel heap is not composed
      (section 14). **Gap.**
    - "a kernel trap (`TARWIN-P` codes, section 35)": `.kernelTrap`
      (`PanicCause.swift:54`) has no constructor outside the package.
    - "the loss of `tessera.init` or of a system-critical process that
      is not restarted": see rule 3 below. **Gap.**
    - §13.10 rule 5 ("the system panics with a diagnostic") and §18.5
      (an uncorrectable error "in kernel memory it panics") name two
      more: `MemoryPressureMachine.panicMisconfigured`
      (`tarwin-mm/Sources/TarwinMM/PressureThread.swift:181`) has no
      conformer outside the conformance guest, whose body is
      `fatalError()`, and `.criticalProcessJetsam` and
      `.uncorrectableMemoryError` (`PanicCause.swift:68`, `:74`) have
      no constructor outside the package.
  - §30.1 ("A panic stops other CPUs, writes the panic record (section
    28.4), and reboots"): as the 3028 entry records, line for line
    (`request_stop` `Panic.swift:256`, `force_stop` `:259`, both empty;
    `write_record` `:289`; `reset` `:319`). The image still runs one
    processor.
  - §30.1 ("Repeated panics on an unconfirmed slot exhaust its tries
    and fall back to the other slot"): the try is spent by tarboot's
    selection before the kernel is entered
    (`tarwin-boot/Sources/TarwinBoot/ProtectedSlotSelection.swift:55`,
    section 6), so a panic needs to do nothing but reset. **Gap
    (evidence):** the sentence has run only on the hosted machine
    (`tarwin-panic/tests/HostedPanic`, the 2538 entry). The panic boot
    check (`tessera/build/tarwin-kernel/boot-check.sh`, mode `panic`)
    starts the kernel staged, without tarboot and without protected
    slot state, and no row of `conformance/e2e/boundaries.tsv` is a
    boot that panicked.
  - §30.2 rule 1 ("The kernel services the platform's hardware
    watchdog"): `WatchdogServicer`
    (`tarwin-panic/Sources/TarwinPanic/Watchdog.swift:79`) and the
    three drivers are constructed by no source outside the tests and
    the live probe; the linked kernel's `extend_watchdog` is empty
    (`Panic.swift:235`, "No watchdog is armed by this composition").
    **Gap that stands.** `SoCWatchdog` ("or the SoC's") has run on no
    machine, emulated or real: the rv64 probe's watchdog is a PCI
    6300ESB driven through `ChipsetWatchdog` (PN-041,
    `tarwin-panic/README.md:308` to `:313`).
  - §30.2 rule 2 ("A soft-lockup detector flags a CPU that has not
    scheduled for 10 s; a hard-lockup detector using NMIs or
    pseudo-NMIs flags one that has not taken interrupts for 20 s. Both
    panic in release images"): `LockupDetector`
    (`Lockup.swift:90`; `noteScheduled` `:168`, `noteInterrupt` `:177`,
    `timerInterrupt` `:333`) has no caller outside the tests and the
    probe. `tarwin-sched` and `tarwin-time` name neither it nor a
    hook for it (`lockupCode`,
    `tarwin-time/Sources/TarwinTime/Counters.swift:78`, the second
    classification the first entry of this section records, is also
    uncalled). **Gap that stands.** "using NMIs or pseudo-NMIs" on
    rv64: the port's sources hold no forced stop
    (`tarwin-arch-rv64/Sources` names no non-maskable interrupt, no
    watchdog and no lockup; its stop is an interrupt a hart with
    sstatus.SIE clear does not take, AR-054, section 18). The rv64 live probe's forced stop is its own
    machine-mode shim, "not an SBI implementation's or the
    resumable-NMI extension" (`tarwin-panic/README.md:310`, PN-041).
    So a hart that masks interrupts can be found by a neighbour and
    cannot be stopped or captured by the port as it is. **Gap.**
  - The live probe has an rv64 machine since PN-041
    (`tarwin-panic/tests/LivePanicProbe/rv64`; QEMU `virt`), which the
    entries of 2445 and 2660 above ("there is no rv64 run") do not
    say. Its five boots are those of the other two machines
    (`tarwin-panic/README.md:72` to `:112`). Not run here.
  - §30.2 rule 3 ("`tessera.init` watches the system-critical
    services ... a service that cannot be restarted panics the
    system"): `CriticalServiceTable`
    (`tarwin-panic/Sources/TarwinPanic/CriticalServices.swift:76`;
    `registerSupervisor` `:122`, `register` `:135`, `processLost`
    `:170`, `restartFailed` `:211`, `poll` `:230`; PN-020: 30 s to
    register a replacement, the fifth loss within 5 minutes panics).
    **Gaps:**
    - No source outside the package's tests and the fuzz target
      constructs the table or calls one of the five. The process exit
      path (`tarwin-task/Sources/TarwinTaskCore/ProcessTermination.swift:116`)
      reports nothing about the band of the process that ended, and a
      job's `jetsamBand` (`tarwin-object/Sources/TarwinObject/JobTree.swift:10`)
      is read by no source of `tarwin-panic`: the table works on
      registrations by the supervisor, and "Only processes the kernel
      has flagged system-critical are reported here" (`:74`) has no
      kernel that flags.
    - `register` and `restartFailed` are what `tessera.init` would
      call, and no system call of §10 carries either (open question
      31).
    - No `tessera.init` exists as a program. The name is in the
      boot-set inventories and measurements (`tarboot`, `tarwin-boot`,
      `tessera/build/tarwin`), not in a source that starts or
      supervises a service.
  - §30.3: nothing moved since the fold of 4705. `RecoveryProgram`,
    `RecoveryMachine` and `RecoveryLink` are still named only by
    `tarwin-panic/recovery` and its benchmark
    (`recovery/Sources/tarwin-recovery-bench/Link.swift:15`, `:118`,
    `:170`); no recovery boot set is built. The workspace was synced
    to 5014 before this entry landed, and the change of 4975 (PN-054;
    read, tests not run) adds the other end of the link: library
    `TarwinRecoveryHost` (`RecoveryHost`,
    `tarwin-panic/recovery/Sources/TarwinRecoveryHost/Host.swift:67`)
    and the tool `tarwin-recover`, hosted Swift that makes the
    program's six requests from another machine. `RecoveryLink` gains
    one conformer, `FileDescriptorStream`
    (`TarwinRecoveryHost/Stream.swift:29`), a hosted file descriptor.
    The gap on the device stands: `RecoveryMachine` is conformed to
    only by the benchmark and the tests, and no boot set holds the
    program.
  - The decisions of this section (PN-001 to PN-053) are in
    `tarwin-panic/decisions.md` and none is in `docs/decisions.md`,
    which §1.4 rule 1 names as the place; the 4705 fold says it of
    PN-053 alone.
  - Status stays Partial: of the section's sentences the linked kernel
    performs the panic for three causes on one processor, writes the
    record to RAM and resets; no watchdog, no lockup detector, no
    supervision of services and no recovery boot set exists in an
    image.

- Folded at 5719 (PN-055, the change of 5696; read, the gate and the
  tests not run), §30.3 ("The recovery boot set (section 6.5) can
  repair or reinstall both slots"):
  the recovery program is now compiled as a kernel would hold it.
  `tarwin-panic/recovery/check-embedded.sh` compiles
  `TarwinPanicRecovery` and the modules it joins as Embedded Swift
  without allocation for the three targets, then a composition of its
  own (`recovery/EmbeddedComposition/Composition.swift`:
  `RecoveryProgram` over `TrfsSlotImages`, `TrfsSlotVolumes`,
  `BootDiagnosticSource` and `NoCarriedTrains`, with the media, the key
  chain, the driver inventory, the stores, the secure element, physical
  memory and the link left as C symbols `recovery_gate_device_*`), and
  links it with unreferenced sections dropped: only those symbols, the
  C memory routines and the stack protector's may stay undefined, and
  the device symbols of repair, restoration, erase, export and the link
  must stay undefined, which shows the linker kept those paths. The
  serial path of `tarwin-recover` is tested over a pseudoterminal
  (`recovery/Tests/TarwinPanicRecoveryTests/SerialTests.swift`,
  `RecoverySerialTests`, four tests). `DiagnosticMemory` and
  `RecoveryMachine` each gain a conformer in that composition
  (`Composition.swift:196`, `:229`), which the decision says is "the
  check's, not an interface". **Gap that stands**, in the script's own
  words: "It does not build or boot a recovery kernel"; no recovery
  boot set exists and nothing implements the device symbols. PN-055 is
  in `tarwin-panic/decisions.md`, not in `docs/decisions.md`.

### §31 LibTessera on Tarwin — Partial

- Kernel side present for objects, ports, memory, threads, time, events,
  channels, processes, endpoints, fences, wake locks and random
  (`tarwin-security/random/Sources/TarwinRandomCore/Stream.swift:39`,
  generation reseed `Epoch.swift:32`); call providers under
  `tarwin-syscall/providers/Sources/TarwinKernelCalls/`.
- User side: `libtessera/Sources/LibTesseraNative` has one typed method per
  call of LibTessera's index and the no-trap paths (time page, port rings,
  per-thread random with reseed on a generation change), one file per row
  of §31's table (`libtessera/README.md`; LT-001 to LT-012).
  `libtessera/Tests/LibTesseraNativeTests` runs it against the kernel's
  `dispatchCall` and call providers on the host for all three instruction
  sets.
- On a target: `libtessera/Tests/TargetProbe/run.sh` runs an unprivileged
  process under QEMU on aarch64, x64 and rv64 whose calls go through
  `LibTessera<NativeHardwareGate>` and LibTessera's generated gate into the
  trap decoders, `dispatchCall` and the handle, log, time and
  system-information providers (LT-018). That covers the register path, the
  argument-block path, records written to and read from process memory,
  typed errors and the §10.1 origin check.
  `libtessera/Tests/check-embedded.sh` compiles the whole surface for the
  native gate as Embedded Swift with allocation forbidden on the three
  kernel targets (LT-017).
- At 2609 the target probe also runs the events, event pairs,
  `Object.signal`, `Object.wait`, `Object.setName`, `Object.info`,
  `Sync.wait32`, `Sync.wake`, `Sync.requeue` and the `OwnerLock` from the
  unprivileged process on the three targets, against the kernel's own
  handle table, event pool and wait tables (`TarwinCallKernel`;
  `libtessera/Tests/TargetProbe/Kernel.swift`, `User.swift`). The kernel
  half checks that its entry count equals the one the process's gate
  counted, so locally refused calls and the uncontended lock are shown not
  to trap. No wait sleeps there (the probe has no scheduler): each is
  satisfied or past its deadline.
- At 2767 the target probe also runs `Channel.create`, `Channel.write`,
  `Channel.read` and `Channel.peek` from the unprivileged process on the
  three targets against the kernel's channel space (`TarwinIPCKernel`,
  `TarwinChannelCalls`): a wire format message built by `MessageEncoder`
  moves an event's handle and decodes on the other end to the same event, a
  short buffer is told the size, an unreadable payload is refused with its
  handle consumed, and a closed end raises `PEER_CLOSED` on the other. The
  kernel half requires the channel and event pools empty afterwards. The
  probe has no memory manager: messages cross through a kernel copy moved
  with the unprivileged accessors, not pinned pages.
- At 3018 the target probe also runs `Port.create`, `Port.post`,
  `Port.wait` and `Port.cancel` on a plain port from the unprivileged
  process on the three targets against the kernel's port space
  (`TarwinIPCKernel`, `PortCalls`, `PortWaitCalls`, `PortEnterCalls`): the
  queue fills and says so, completions come back in order as user
  completions with the kernel's timestamp, an empty port is told apart by
  poll and by a passed deadline, a completion whose destination the process
  cannot write stays queued, and Write and Wait are each required. The
  kernel half requires the port pool empty afterwards. Ring-backed ports
  are not run there: the probe has no Memory objects. From the same
  sequence the probe's kernel half reaches process memory through the
  architecture packages' copy routines (`TarwinUserCopy`), following
  `tarwin-syscall/tests/UserTrapProbe`, whose boot code no longer carries
  accessors of its own.
- The hypervisor domain (§33 rule 5): `libtessera/Sources/LibTesseraNative/Hypervisor.swift`
  has one typed method per operation of §23.3 over HV-015's numbers and
  word layouts, a strictly decoded `VirtualCpuExit`, the dirty log read in
  64-word pieces into the caller's bitmap, and `virtualCpuComplete`
  (LT-025 to LT-028). `Tests/LibTesseraNativeTests/HypervisorKernelTests.swift`
  runs it on the three calling conventions through the kernel's
  `VirtualMachineCalls` and `IntegerRegisterCalls`, handle table, exit
  wire, register banks, exit completion and idle-aware run; the guest and
  stage two are a script (host evidence only, no hardware entry).
  `tvmm` does not use it yet.
- Gaps: on a target only the calls of the target probe have been made
  through this surface (handles, events, object waits and properties,
  wait-on-address, channels, plain ports, log, time, system information),
  and none of
  its waits
  blocks; every other row has been exercised on the host only. Rows whose
  kernel
  mechanism is a system service ("The System channel", "Grants and
  presence", "Namespace" service side) have the client methods only; the
  Launcher, Namespace and Presence services do not exist.
- Read at 2465. "Device streams": the provider is `StreamCalls`
  (`tarwin-syscall/providers/Sources/TarwinKernelCalls/StreamCalls.swift:45`)
  over a `StreamContext` protocol (`:28`). **Gap:** nothing conforms to
  `StreamContext` outside tests, so no kernel `Stream` object or
  kernel-mediated ring stands behind the calls.
  Since EX-156 `KernelStreamContext`
  (`tarwin-syscall/streams/Sources/TarwinStreamKernel/KernelStreamContext.swift`)
  conforms to it over `KernelStreamSpace`, which creates the two ends of a
  stream as headers of type Stream and enforces slot ownership, rights and
  `OVERRUN`. **Gap that remains:** the kernel composition links neither,
  and `Device.list`, `Stream.open` and `Stream.control` end at
  `StreamCallMachine.forwardStream`, which nothing implements, there being
  no Devices service. Since LT-033 LibTessera also has the device end's
  five calls (`libtessera/Sources/LibTesseraNative/StreamDevice.swift`),
  and `libtessera/Tests/LibTesseraNativeTests/StreamKernelTests.swift`
  runs both ends through `KernelStreamSpace`; the gaps above are
  unchanged. "GPU": the specification
  was corrected (TW-031). The row named a `GpuDevice` object that
  LibTessera's section 17 ("LibTessera has none"), §9.1's type table and
  §22 do not have; `libtessera/Sources/LibTesseraNative` rightly has no
  GPU or fence method (only the object-type code, `Types.swift:94`), and
  the kernel side is `tarwin-gpu` (see §22).
- At 2436: `Thread.spawn` is composed in the library from `Memory.reserve`,
  `Memory.create`, two fixed maps and the train-private `Thread.create` and
  `Thread.start` (`libtessera/Sources/LibTesseraNative/ThreadCreation.swift`,
  LT-013 to LT-015), and the server side of synchronous calls
  (`serviceReceive`, `serviceReply`, `Channels.swift`, LT-016) checks a
  reply locally before entering the kernel. Host evidence only
  (`Tests/LibTesseraNativeTests/ThreadAndServiceTests.swift`).
- At 2511: `Tests/LibTesseraNativeTests/ObjectKernelTests.swift` runs
  LibTessera's handle, event, `Object.info`, `Object.wait` and
  wait-on-address methods over the kernel's own handle table, event pool
  and wait tables (`TarwinCallKernel`, EX-134), with host threads in place
  of the scheduler, and `PresenceKernelTests.swift` drives the grant calls
  through `PresenceCalls`. Host evidence: it replaces a test double with
  kernel package code for those rows and adds nothing on a target; the
  target evidence for §31 is still the probe of LT-018, which composes the
  handle, log, time and system-information providers only.
  At 2527 `ChannelKernelTests.swift` does the same for channels: wire
  messages and handles through the kernel's channel pair and its write,
  read and peek handlers, and the kernel-built startup message read from a
  bootstrap channel (host evidence).
- At 2632: `Tests/LibTesseraNativeTests/TaskKernelTests.swift` runs
  LibTessera's job, process and thread methods (`Job.create`,
  `Job.setPolicy`, `Job.kill`, `Job.freeze`, `Job.thaw`, `Process.kill`,
  `Process.suspend`, `Process.resume`, `Process.current`, `Process.exit`,
  `Thread.create`, `Thread.start`, `Thread.current`, `Thread.id`,
  `Thread.setQos`, `Thread.setRealtime`, `Thread.kill`, `Thread.exit`) over
  the kernel's job tree, process and thread pools, per-process handle
  tables and lifecycle (`KernelTaskSpace`, `KernelThreadSpace`,
  `KernelTaskContext`). TERMINATED is observed through `Object.wait` on the
  process, thread and job handles. The test supplies the scheduler's half
  (taking a stopped or kicked thread off its CPU and reporting it with
  `threadStopped`), accepts every stack as mapped, and creates processes
  through `createProcess` directly, since `Process.launch` has no kernel
  conformer (`ProcessLaunchContext`). Host evidence only.
- At 4197 (written as "At 3814"; the change landed as 4197):
  `Sources/LibTesseraNative/Launcher.swift` adds the Launcher's
  train-private `Process.create` and `Process.start` (section 11.2, EX-146,
  EX-147, LT-029), and `TaskKernelTests.swift` runs them over the kernel's
  `ProcessCreationCalls` and `KernelTaskContext` on the three ISAs: the
  process is made in the job with the identity the options state, the
  bootstrap channel leaves the Launcher's table and is the child's only
  handle, the main thread is held until the one `Process.start` (a second
  is `BadState`), the process holds only the entitlements both asked for
  and declared by the executable, and each refusal (`AccessDenied`,
  `WrongType`, `InvalidHandle`, `InvalidArgument`, `NotFound`,
  `QuotaExceeded`) leaves the bootstrap handle with the caller and no
  process behind. The test supplies `prepareProcess` (the address space and
  loaded image), which has no kernel conformer on main. `Process.launch`
  (the application's request, served by the Launcher) still has no kernel
  conformer. Host evidence only.
  (Read against its sources at 4230 and stands: `Launcher.swift:62`,
  `:79`; the three tests at `TaskKernelTests.swift:900`, `:961` and
  `:1040`, the first two on the three ISAs. Not run here.)
- After 6690: `Sources/LibTesseraNative/Performance.swift` and `Probes.swift`
  add the last five assigned calls that had no LibTessera method: the four
  `PerformanceSession` calls (section 28.3, EX-003, LT-034) and
  `Probe.attach` (section 27.4, LT-035), with `PerformanceSample` and the
  no-trap `ProbeRingReader`. `InstrumentKernelTests.swift` runs them on the
  three ISAs over the kernel's handle table, `ResourceDirectory`, session
  objects, `CpuCounters`, `attachSignedProbeImage` and last-close detach,
  and compares the sample reader and the ring reader with the kernel's
  writer, parser, ring map and consumer. **Gap that remains:** no kernel
  call provider decodes these five calls (the test's `InstrumentCalls`
  does, with the words of LT-034 and LT-035), no call creates a probe map
  or maps a ring's storage and cursors into a process, and nothing
  delivers a session's sample records to its owner; the counter unit and
  the signature check are the test's. Host evidence only.
- After 7424: `Sources/LibTesseraNative/TraceRing.swift` adds the writing
  end of a thread's trace ring (section 28.2, "user trace events written
  by LibTessera's `Trace` calls into per-thread rings without system
  calls"; LT-037): `ThreadTraceRing` has the six `Trace` operations, takes
  the time from the time page and never enters the kernel, and
  `TraceEnableMap` is the shared bitmap of LibTessera section 20.1, one
  bit per category by a fixed hash of its name. `TraceRingTests.swift`
  holds it to `tarwin-trace`'s `parseUserTraceRecord`,
  `encodeUserTraceRecord`, `userTraceShape` and the geometry of
  `UserTraceProducer`. **Gap that remains:** nothing maps a ring, its
  counts or the bitmap into a process, no trace service reads one or sets
  a bit, and how a thread is told where they are is still open question
  36; the test owns the bitmap and the count read. Host evidence, and
  `check-embedded.sh` for the three targets.
  (Read against its sources at 7266 and stands: `Performance.swift:66`
  to `:101`, `PerformanceSample` `:119`; `Probes.swift:38`
  `probeAttach`, `:68` `ProbeRingReader`; `InstrumentCalls` at
  `Tests/LibTesseraNativeTests/InstrumentKernel.swift:315`; 17 tests in
  `InstrumentKernelTests.swift`. The kernel has the operations behind
  decoded arguments, `performanceSessionCall`
  (`tarwin-trace/counters/Sources/TarwinCounterCalls/Calls.swift:31`)
  and `attachSignedProbeImageAfterAuthority`
  (`tarwin-probe/Sources/TarwinProbe/Native.swift:63`), and no
  `CallProvider` that decodes the calls' words, as section 28.3
  records. Not run here.)
- After 7400 (section 21.2, "Operations are submitted through port
  rings"; LT-036): `SubmissionRing` gains `endpointConnect`,
  `endpointSendTo` and `endpointReceiveFrom`
  (`libtessera/Sources/LibTesseraNative/Submissions.swift`), so each of
  the eight operations `EndpointRingCalls` carries (NET-060) has a typed
  ring method. `NetworkKernelTests.swift` writes them to a ring and has
  the kernel's reader (`PortSubmissions`), interpreter
  (`CorePortRingWork`) and carrier (`EndpointRingCalls`) run them on the
  loopback worker: a stream accepted, connected, sent and received; a
  datagram with its destination and source; a batch each way; a refusal
  arriving as the operation's completion with the code the system call
  returns; no gate entry and no post to a port handle for any of them.
  This supersedes, for endpoints, the sentence of the 2713 entry below
  that ring operations have no backend to run against. **Gap that
  remains:** the test is the composition (it holds the port's queue and
  calls the drain); no kernel links `EndpointRingCalls` into a port's
  ring turn. Host evidence only.
  Read against its sources at 7431; it stands (`Submissions.swift:279`,
  `:288`, `:304`; outside tests `EndpointRingCalls` is named only by
  `tarwin-net/Sources/TarwinNet/EndpointRing.swift`). Tests not run
  here.
- At 2713 (landed at 2722): `Tests/LibTesseraNativeTests/PortKernelTests.swift` runs
  LibTessera's port methods (`Port.create` plain and with a ring
  descriptor, `Port.post`, `Port.wait`, `Port.cancel`, `Port.enter`, the
  ring-reading `portWait`, `portFlush` and `SubmissionRing`) over the
  kernel's port pool and its providers (`KernelPortSpace`,
  `KernelPortContext`, `PortCalls`, `PortWaitCalls`, `PortEnterCalls` in
  `tarwin-ipc/kernel`): order and kind of posted completions, a full queue,
  READABLE through `Object.wait`, sleepers woken one a completion, a sleeper
  cancelled by closing its name, rights on a port name, submissions taken at
  one entry and their completions read from the ring with none, refused
  ring creations leaving nothing behind, and the ring's pin lasting as long
  as the port. The test owns the Memory object's pages and pins, and the
  owner of the one asynchronous call submitted; the signal, timer, channel,
  file and endpoint ring operations have no kernel-composed backend to run
  against. Host evidence only.
- **Disagreement between two kernel readers of a buffer list.**
  `Endpoint.send`/`receive` and `File.read`/`write` take `[Buffer]`.
  `TarwinKernelCalls` validates the list as 16 bytes an entry
  (`tarwin-syscall/providers/Sources/TarwinKernelCalls/EndpointIoCalls.swift:104`,
  `:168`, `:176`; `FileIoCalls.swift:113`), which is what LibTessera
  encodes (LT-023). `TarwinNet` copies in and decodes 24 bytes an entry
  (`tarwin-net/Sources/TarwinNet/EndpointCalls.swift:517`, `:690`, `:792`,
  `:1038`, `:1081`, `:1196`, decoder at `:1643`). Tarwin.md states no
  layout; LibTessera.md section 2.1's "24" is the width of `Buffer` in a
  Kira caller. Until the two agree, a send or receive that passes the
  entry check is read with the wrong stride by the network stack:
  `libtessera/Tests/LibTesseraNativeTests/NetworkKernelTests.swift` marks
  its stream and datagram transfers as a known issue for that reason.
  Endpoint creation, bind, listen, connect, accept and options are not
  affected.
  (Closed by NET-059: `TarwinNet` reads 16 bytes an entry,
  `bufferEntryBytes` and `decodeBufferVector` in
  `tarwin-net/Sources/TarwinNet/EndpointCalls.swift`, and
  `NetworkKernelTests` runs its transfers with no issue recorded. The
  known-issue wrapper in that test file is the library's to remove.
  Removed after 7400: the transfers there are plain expectations.)
- The entry the change of 3077 wrote above (plain ports in the target
  probe, user memory through `TarwinUserCopy`) was read against
  `libtessera/Tests/TargetProbe/Kernel.swift` at 3525 (`PortCalls`,
  `PortWaitCalls` and `PortEnterCalls` at `:467` to `:471`, the import
  at `:25`) and stands as written; the probe was not run. It is a test
  composition: the kernel half is the probe's, not the linked kernel,
  which still has no port (section 16).

- The rows "Time" and "Namespace" at 3717. "Time": the timer objects of
  the row now keep the clock LibTessera's `Timer.create` names and the
  wake option of `Timer.set` (section 17, the entry of 3636); the only
  kernel behind the timer calls is still the hosted one. "Namespace":
  the kernel `Node`, `File` and `Watch` objects have an owner in the
  kernel profile (`TRFSKernel`, section 20, the entry of 3707) and no
  call context over it, so `Node.lookup`, `File.read` and `Watch.read`
  made through LibTessera still reach test doubles only
  (`libtessera/Tests/LibTesseraNativeTests/Support.swift` conforms to
  `NamespaceContext`); the row's "and file-system servers" has no
  kernel object, and the Namespace service does not exist.

- The row "GPU devices, buffers and fences" and section 10.1 at 4486
  (LT-030). `libtessera/Sources/LibTesseraNative/DeviceKit.swift` makes
  the fifteen calls of the device bank, so a driver's DeviceKit runtime
  has a way into sections 19 and 22.2 from inside LibTessera's code;
  the public surface still has no device or fence type.
  `libtessera/Tests/LibTesseraNativeTests/DeviceKernelTests.swift` runs
  them on the three instruction sets through `TarwinDevice`'s providers
  and `TarwinGPU.FenceCalls`. Gaps: for interrupt inventory, vector
  allocation, the IOMMU domain, doorbell grants, DMA buffers and
  firmware calls only the provider's word decoding is the kernel's, the
  test answers the locked query (its type has no public way to be
  issued outside `TarwinDevice`), and the fence test's timeline is the
  test's; nothing here runs against `TarwinDeviceKernel` or on a
  target. The call that resolves a `DeviceSlotHandle` (PD-026) has no
  kernel entry and so no method. The performance-session calls and
  `probeAttach` have call numbers and no kernel provider, and no
  method.

- Re-read row by row, caller by caller, at 4581 (last at 2465). What
  the earlier entries say of each row's tests stands; this entry is who
  runs the row outside tests.
  - **Gap, the section's first sentence ("Tarwin is LibTessera's native
    backend"):** no process runs on the native backend.
    `import LibTesseraNative` occurs only under `libtessera/Tests` and
    `libtessera/Benchmarks` (searched in every package and in
    `tessera/build`): no early process, system service, driver, `tvmm`
    or conformance guest is built on it, so every row below has host
    tests and, for the calls of the target probe, an unprivileged test
    process as its only callers.
  - **Gap, "Every LibTessera guarantee is enforced by the kernel":** the
    linked kernel enforces none, since its exception dispatch panics on
    a system call (section 10, the re-read of 4254). `TarwinCallKernel`,
    `TarwinIPCKernel`, `TRFSKernel`, `TarwinDeviceKernel`,
    `TarwinGPUKernel`, `TarwinMMCalls` and `TarwinPowerCalls`, which
    hold the call contexts of the rows, are not in its module list
    (`tessera/build/tarwin-kernel/build-kernel.sh:96` to `:142`); the
    kernels that answer LibTessera's calls are the hosted one
    (`tessera/build/tarwin-hosted`) and the test compositions. Of the
    nine guarantees of the enforcement ledger the sentence cites
    (`tessera/roadmap/16-libtessera.md` section 21.4, column "Native
    kernel"), the kernel packages hold a mechanism for the handle
    rights (section 9), the rights on received handles (section 16),
    file access per handle and name resolution from a `Node` (section
    20.4) and process and job limits and kill (section 11);
    "Entitlements (network, jit, realtime, devices)" is as section 25
    records it, decisions without a caller in a kernel.
  - Objects and handles; Events; Threads and synchronization; Processes
    and jobs: the kernel call context conforms to the providers'
    contexts (`HandleCallContext`, `ObjectPropertyContext`,
    `EventNamespace`, `WaitCallContext`, `ObjectWaitParkContext`,
    `ThreadObjectContext`:
    `tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift`;
    the job, process and thread contexts: `TaskContext.swift`,
    `ThreadSpace.swift`, `ThreadControl.swift`, `ProcessCreation.swift`).
    Its machine boundaries (`CallMachine`, `ThreadControlMachine`,
    `ExceptionMachine`, `ProcessLaunchMachine`) have conformers only in
    tests and probes. `ThreadSpawnContext` and `ProcessLaunchContext`
    have a conformer only in the hosted kernel. "the Launcher holds the
    `Launch` resource": the check exists, no source constructs the
    resource registry (section 9, the re-read of 3607), and there is no
    Launcher.
  - Ports and completions: `KernelPortContext` and
    `KernelObserverContext` (`tarwin-ipc/kernel/Sources/TarwinIPCKernel`)
    are generic over `PortCallMachine`, which only tests and the target
    probe implement (section 16, the re-read of 4400).
  - Memory: `MemoryCallContext`
    (`tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift:14`) has
    one conformer outside tests, the hosted kernel's
    (`tessera/build/tarwin-hosted/Sources/TarwindKernel/MemoryObjects.swift:132`);
    `MemoryObjectContext`
    (`tarwin-syscall/providers/Sources/TarwinKernelCalls/MemoryObjectCalls.swift`)
    has none. No native kernel context joins the memory calls to
    `tarwin-mm`.
  - Time: `TimePage` reads the counter through `CounterSource`
    (`libtessera/Sources/LibTesseraNative/Time.swift:39`, `:45`), which
    only `Tests/LibTesseraNativeTests/FastPathTests.swift:14`
    implements, so the library has no reader of an architectural
    counter. `TimeCallClock` is implemented by tests and the target probe,
    `TimeDetailsSource` by tests; the timer calls end at
    `TimerCallMachine`, implemented by tests (section 17).
  - Channels and IPC: `KernelChannelContext` conforms to the creation
    and handle contexts; `ChannelCallContext` has no conformer outside
    tests, and the service contexts end at `ServiceCallMachine`,
    implemented by one test rig (section 16).
  - The System channel: the client is
    `libtessera/Sources/LibTesseraNative/SystemChannel.swift`; no source
    is the other end of `tessera.system` (unchanged).
  - Namespace: `NamespaceContext` and `FileIoContext` have conformers
    in `trfs/kernel/Sources/TRFSKernel` (`KernelNamespaceCalls.swift`,
    `KernelFileIoCalls.swift`; section 20, folded at 4111), which
    supersedes the sentence above that `TRFSKernel` has no call context
    over it. They end at `FileCallMachine`, implemented by its tests.
    Nothing registers the `Namespace` resource, and there is no
    Namespace service.
  - Grants and presence: the rule on rights is enforced where a handle
    is made and where an object is created
    (`tarwin-object/Sources/TarwinObject/Handle.swift:49`,
    `ObjectHeader.swift:56`). **Gap:** `PresenceContext` has no
    conformer outside tests, and no source outside the tests and the
    conformance guest creates an object of kind `presence`.
  - Network: `EndpointCallContext` has a conformer in the hosted kernel
    only (`tessera/build/tarwin-hosted/Sources/TarwindKernel/EndpointRegistration.swift`);
    `EndpointIoContext` has none. The disagreement over the buffer
    list stands as written above: `tarwin-net` still copies 24 bytes
    an entry (`tarwin-net/Sources/TarwinNet/EndpointCalls.swift:548`,
    `:728`, `:830`), the provider still checks 16
    (`EndpointIoCalls.swift:104`, `:168`, `:176`), and
    `NetworkKernelTests.swift:191` still marks the transfers a known
    issue. (The stride is closed by NET-059: both readers take 16
    bytes an entry.)
  - Device streams: unchanged. `StreamContext` has no conformer outside
    tests, and no source names the object kind `stream`
    (`tarwin-object/Sources/TarwinObject/ObjectKind.swift:18`) or
    raises `OVERRUN` for one: the two user-space rings that count
    overruns are drivers' own (`drivers/mac-audio`, `drivers/mac-hid`),
    not kernel-mediated.
  - GPU devices, buffers and fences: the fence and doorbell contexts
    have kernel conformers (`KernelFenceContext`,
    `KernelGpuDoorbellContext`, GP-052) over `FenceCallMachine` and
    `DoorbellCallMachine`, which tests implement (section 22).
  - Power and thermal: `PowerCallBridge`
    (`tarwin-power/Sources/TarwinPowerCalls/PowerCallBridge.swift:64`)
    conforms to `PowerCallContext` over `PowerCallHost` and
    `PowerCallUserMemory`, which no source outside tests implements; no
    source outside tests names the object kind `wakeLock`, so no
    `WakeLock` object is made (section 26).
  - Random: **gap, "reseeds them when the kernel reports a
    virtual-machine generation change".** The kernel side returns the
    generation with each seed and requires the caller to compare it
    with a shared observation before every draw
    (`tarwin-security/random/Sources/TarwinRandomCore/Epoch.swift:23`
    to `:45`; `TarwinRandomCalls/RandomCalls.swift:5`), and
    `ThreadRandom.fill` takes that observation as a `RandomEpochSource`
    (`libtessera/Sources/LibTesseraNative/Random.swift:13`). Nothing
    conforms to `RandomEpochSource` outside
    `Tests/LibTesseraNativeTests/FastPathTests.swift:161`, and nothing
    conforms to `KernelRandomCallContext` or `RandomCallContext`
    outside tests: no kernel publishes the generation to a process and
    no process reads it. The generation itself is read from the
    platform by `tarboot` (`Sources/Tarboot/QEMUGeneration.swift`,
    `Q35GenerationTable.swift`) and by the W1 bootstrap on aarch64
    (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/KernelGeneration.swift`).
    The specification named no way
    for the kernel to report a change; corrected (TW-042: a read-only
    page mapped into every process, section 10.4). The two providers
    of `Random.fill` still take different words (section 10).
  - Diagnostics: `LogCallContext` is implemented by tests and the
    target probe, `TraceCallContext` by tests, `DebugCallContext` and
    `CrashReporterContext` by nothing outside tests; crash reporting
    is as section 11.4 records it (the re-read of 4230).

- The row "Processes and jobs" on a target, and section 11.5, at 5565.
  The target probe (`libtessera/Tests/TargetProbe`) now makes the job
  calls and `Process.current` from the unprivileged process on the
  three instruction sets: `JobControlCalls` and `ProcessCurrentCalls`
  over `KernelTaskContext` and the kernel's task space, with the
  process started holding a handle to the root job. It checks a job
  made under the caller's, a looser policy refused at creation and by
  `Job.setPolicy`, `Manage` required, a process refused as a job,
  freeze, thaw, kill, a killed job admitting nothing, and at the end
  the job reclaimed with only the root left. A test composition, like
  the rest of the probe; processes and threads are not created in it.
  - **Gap, section 11.5 (a job with no process left that can have none
    again signals TERMINATED):** `Job.kill` of a job that is already
    empty publishes nothing. `JobControlCalls` kills with
    `tree.kill(key)`
    (`tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:161`),
    the form without an observer, and `JobTree.publishTerminationIfDead`
    (`tarwin-object/Sources/TarwinObject/JobTree.swift:505`) marks the
    job's exactly-once publication as made there. The kill that
    `KernelTaskContext.withJob` makes afterwards with `jobTerminated`
    as its observer
    (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskContext.swift:220`)
    then finds it already published, so the object's signal word never
    gains TERMINATED and a waiter on the job sleeps for ever. A job
    emptied after the kill is not affected: its last `detach` carries
    the observer. Seen on all three targets in the probe (a wait on the
    killed job timed out) and on the host:
    `libtessera/Tests/LibTesseraNativeTests/TaskKernelTests.swift`
    (`killingAnEmptyJobTerminatesIt`) marks the signal a known issue,
    and the probe does not ask for it. The fix is the provider's or the
    tree's (kill through the context's observer, or do not mark the
    publication made when there is no observer); neither is
    LibTessera's.

- The rows "Time" and "Random" on the process side, at 5802 (LT-031,
  LT-032). The two gaps the re-read of 4581 records for them in the
  library are closed. "Time": `ArchitecturalCounter`
  (`libtessera/Sources/LibTesseraNative/Counter.swift`) conforms to
  `CounterSource` with one ordered counter instruction per instruction
  set (`libtessera/Sources/LibTesseraCounter/counter.S`), and
  `TimePage(page:)` uses it; `Tests/check-embedded.sh` assembles the
  routine for the three targets, requires exactly one counter
  instruction in it and links it with the library, and
  `Tests/LibTesseraNativeTests/SharedPageTests.swift` reads clocks from
  a page `TimePageWriter` calibrated at the host's counter with no
  kernel entry (x64 host here; the aarch64 and rv64 routines are
  assembled, not executed). "Random": `GenerationPage`
  (`GenerationPage.swift`) conforms to `RandomEpochSource` over the page
  of TW-042, with the layout and place of LT-031; the same tests draw
  through `ThreadRandom` against it, reseed when the page changes, draw
  nothing from an unpublished or half-replaced page, and read while
  another thread replaces the generation without seeing a torn one.
  **Gaps that remain:** no kernel source maps a page at
  `GenerationPage.address` or writes those words, so the layout has a
  reader and a test writer only; the target probe reads neither page,
  and its boot code does not grant the unprivileged mode the counter
  (`CNTKCTL_EL1.EL0VCTEN`, `scounteren.TM`), so the counter has not
  been read from a process on a target.
- Folded at 6370 (the change of 6253; read, tests not run), the Time
  row with §17.2.
  `libtessera/Tests/LibTesseraNativeTests/TimerKernelTests.swift`
  drives LibTessera's `TimerCalls` over the kernel's own timer space
  (`TarwinIPCKernel.KernelTimerSpace`), with the test as the clock and
  as each CPU's timer interrupt. It shows the two sides agree on the
  call's form. It is a composition made by a test: the linked kernel
  still does not list `TarwinIPCKernel`, so the gap of the Time row
  stands.

### §32 Limits — Partial

- Enforced in source: handles (`tarwin-object/Sources/TarwinObject/Handle.swift:2`),
  channel queue, ring entries, CPUs in the scheduler and the allocator
  (see §14), probe budget. Threads per process: default and policy ceiling
  `tarwin-object/Sources/TarwinObject/JobTree.swift` (`ThreadLayout`), applied
  to a job that states no width at
  `tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift`
  (`JobPolicyWire.limits`, EX-130), enforced at thread admission
  `tarwin-object/Sources/TarwinObject/ProcessExecution.swift` (`join`).
- Row by row at 2464. CPUs:
  `tarwin-sched/Sources/TarwinSched/SMPCoordinator.swift:182`,
  `PlacementBoard.swift:42`. Physical memory:
  `tarwin-mm/Sources/TarwinMM/PhysicalMemoryMap.swift:62`. Processes,
  threads and handles as job policy ceilings:
  `tarwin-object/Sources/TarwinObject/JobTree.swift:41`. Channel message:
  `tarwin-ipc/Sources/TarwinIPC/ServiceCall.swift:106`. Channel queue:
  `tarwin-ipc/Sources/TarwinIPCChannels/ChannelQueue.swift:45`, `:46`.
  Port pending packets: `tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:110`,
  `PortCredits.swift:11`. Ring entries:
  `tarwin-ipc/Sources/TarwinIPC/Ring.swift:21`. Memory object size:
  `tarwin-mm/Sources/TarwinMM/MemoryObject.swift:28`. Timers:
  `tarwin-time/Sources/TarwinTime/OneShotTimers.swift:148` (a bound on
  one queue's storage; that a process has one such queue is the
  composition's to establish). Virtual machines and virtual CPUs:
  `tarwin-hv/Sources/TarwinHV/Guest.swift:84`, `:246`. Probe budget and
  map capacity: `tarwin-probe/Sources/TarwinProbe/Profile.swift:6`, `:8`.
- "Mappings per process | 1,048,576": closed at 2635 (MM-195).
  `maximumMappingsPerProcess`
  (`tarwin-mm/Sources/TarwinMM/AddressSpace.swift:158`) bounds the
  mapping-record storage an address space is given; `UserAddressSpace.init`
  refuses more (`:177`).
- **Gaps:** "NUMA nodes | 64": no NUMA code in any kernel package (only the
  conformance catalogue key, the host-suite registry entry and the guest's
  limit table, `conformance/guest/Sources/GuestCases/Limits.swift`).
- Folded at 4484 (AC-037, the change of 4482; read, not run):
  `limits.mappings` has a guest case
  (`conformance/guest/Sources/GuestCases/Limits.swift`,
  `conformance/check-limits-guest.sh`) that finds the most mapping
  records `TarwinMM` accepts for an address space, maps single pages
  until the kernel refuses, alone and from every processor, and shows
  in a second, eight-record address space that the refused mapping is
  admitted once a record is released. It drives the package on the
  machine directly; no kernel image with a process is involved. NUMA
  nodes remain the one row without a case.

### §33 Versioning — Mechanism

- `tarwin-update/Sources/TarwinUpdate/Versioning.swift` holds the rules as
  functions: rule 1 train order and `YY.M.W` text (`TarwinTrainVersion`);
  rule 2 LibTessera admitted only with the train's own system-call table
  (`admitLibTessera`); rule 3 the twelve-version Driver API window
  (`DriverAPIWindow`, `driverBlocking`, UP-006); rule 4 the 52-train window
  and block admission (`TrainWindow`, `admitBootBlock`); rule 5
  (`hypervisorDeclarationAvailable`, UP-016).
- Rule 3 at driver launch:
  `tarwin-device/Sources/TarwinDeviceKit/Launch.swift:61`. Rule 4 in the
  boot package: `tarwin-boot/Sources/TarwinBoot/TrainWindow.swift:39`; the
  linked kernel checks the handed-off block's train in its bootstrap
  (IM-012). Rule 6: [`TARWIN-CHANGES.md`](../TARWIN-CHANGES.md), validated
  by `tarwin-update/Sources/TarwinUpdate/ChangeLog.swift` (`checkChangeLog`,
  UP-015).
- Gaps: the 52-train window exists twice (`tarwin-boot` and
  `tarwin-update`); `VersioningTests`
  (`bootBlockAdmissionAgreesWithTheBootDecoderOnRealBlocks`) checks that
  the two admit the same producers. `admitLibTessera` is not
  called by the loader or the system-call entry. `checkChangeLog` runs on `TARWIN-CHANGES.md` through
  `tarwin-update/Sources/tarwin-changes-check` (UP-025), but no train build
  invokes that tool yet. Rechecked at 2464: outside
  tests, `admitLibTessera`, `admitBootBlock` and `checkChangeLog`
  (`Versioning.swift:289`, `:178`, `ChangeLog.swift:65`) are called only
  by the package's benchmark
  (`tarwin-update/Sources/tarwin-update-bench/main.swift:192`, `:245`).
- Re-read clause by clause at 3564, caller by caller. The entries above
  stand; the searches were repeated (outside tests `admitLibTessera`,
  `DriverAPIWindow`, `driverBlocking` and
  `hypervisorDeclarationAvailable` are named by no source but
  `Versioning.swift` itself; `admitBootBlock` and `checkChangeLog` by
  the benchmark and, for the second, `tarwin-changes-check`). Added:
  - **Gap, rule 1** ("Tarwin carries the train's version"): the kernel's
    train exists twice in a build and nothing joins the two.
    `build-kernel.sh` takes the train as its third argument
    (`tessera/build/tarwin-kernel/build-kernel.sh:25`, default 26.11.1)
    and gives it to the image linker for the image header (`:288`,
    `--train`). The code's train is a source constant,
    `TarwinTrainVersion.current`
    (`tarwin-boot/Sources/TarwinBoot/TrainWindow.swift:24`: year 26,
    month 11, week 1), and that constant is what the bootstrap compares
    a handoff with (`Sources/TarwinKernel/Bootstrap.swift:37`). No
    source of `tessera/build/tarwin-kernel` passes the argument to the
    compile. So a kernel built as any train but the first carries one
    train in its header and judges boot blocks as another. Read, not
    built with a second train.
  - **Gap, rule 4** ("The kernel of train T accepts blocks from
    `tarboot` and from kernels of the 52 trains ending at T"): the
    linked kernel accepts one train. `decodeHandoff`
    (`Bootstrap.swift:29`, "accept only a producer of this kernel's
    train") calls `bootTrainAccepted` with a history of one element,
    the current train itself (`:39` to `:42`). `validBootTrainWindow`
    (`TrainWindow.swift:39`) takes the window as a list the caller
    supplies ("explicit rather than recomputed from calendar
    arithmetic") and no source holds or builds a list of approved
    trains: the kernel image has no such table and the train manifest
    of section 29 carries none to it. At the first train the two agree,
    since 26.11.1 has no predecessor; from the second train on, a soft
    reboot from the previous train's kernel (§29.3) would be refused by
    the kernel it enters. The second implementation of the window
    (`tarwin-update`, `TrainWindow`, `Versioning.swift:81`) is still
    reached only by the benchmark.
  - Rule 2: as recorded. What a kernel does with a LibTessera of another
    train is not decided in any composition, because none loads one.
  - Rule 3: the window is checked in the hosted DeviceKit model's
    launch plan (`tarwin-device/Sources/TarwinDeviceKit/Launch.swift:132`,
    `driverAPIOutsideWindow`). DeviceKit.md 19.2 has "the twelve Driver
    API versions ending with its own month" and "The manager and the
    kernel implement every version in the window"; one Driver API
    version exists (26.11, `DriverAPIVersion.first`,
    `Versioning.swift:208`), so there is nothing yet for a kernel to
    bridge and the rule is untested beyond the admission arithmetic.
  - Rule 5: as recorded; no hypervisor call provider is in a kernel that
    serves a process (section 23), so nothing consults
    `hypervisorDeclarationAvailable`.
  - **Rule 6, defect in the record at 3564.**
    [`TARWIN-CHANGES.md`](../TARWIN-CHANGES.md) has one entry, 26.11.1,
    with the nine headings at line starts (`Additions` `:7`, `Removals`
    `:9`, `Semantic changes` `:11`, `Encoding changes` `:37`,
    `Producer notes` `:88`, `System calls` `:95`, `Driver API` `:97`,
    `Boot protocol` `:99`, `Security` `:103`; counted by script, the
    checker not built). Two damages, neither of which `checkChangeLog`
    looks for, since it reads headings only (`ChangeLog.swift`):
    line 233 is 221 zero bytes, on main since sequence 3010 (found by
    reading the file at each sequence between 2983 and 3028; the change
    of 3010 added the paragraph that follows it), and line 51 joins two
    paragraphs mid-sentence ("Probe images are one canonical ELF64
    container with an exact signed A panic record's log and trace tails
    are now read from the live rings"), there since before 2700. The
    file is the packages' record, not this audit's; both are for its
    writers to repair. The zero bytes make text tools treat the file
    as binary.
  - Rule 6 at 3607: the zero bytes are gone. The file had them up to
    sequence 3604 and has none from 3605 (counted at 3575, 3605 and
    3607); the entry has 9 headings at the same lines and the file is
    text again. The joined paragraphs of line 51 are still there.
  - Rule 6 at 3706 (UP-038, folded at 3717; read, tests not run): a
    train manifest is signed only with a change log that records its
    train. `TrainSigningIdentity.sign(manifest:changes:)`
    (`tarwin-update/Sources/TarwinTrainSigning/TrainSigning.swift:223`)
    decodes the manifest, runs `checkChangeLog` on the log's bytes for
    the train the manifest names and returns `.changeLog(finding)`
    without signing unless the log conforms; the form without a log is
    gone. This answers "no train build invokes that tool" above where a
    train is published. **Gap that remains:** outside the tests the
    callers of `sign` are the benchmark and the soft-reboot probe's
    train (`tarwin-update/Sources/tarwin-probe-train/main.swift:109`),
    which build a log of nine headings saying "none" for a train they
    invent; no build signs a train with
    [`TARWIN-CHANGES.md`](../TARWIN-CHANGES.md). The file at 3717: one
    entry, 26.11.1, the nine headings at lines 7, 9, 11, 37, 88, 95,
    97, 99 and 103, no zero byte, and the joined paragraphs of line 51
    still there.
  - Rule 6 cites "the headings of TIR.md section 24.8". `TIR.md` is not
    in the roadmap folder (open question 1), so the five headings the
    checker takes from it (`ChangeLog.swift`, `ChangeLogHeading`)
    cannot be compared with their source here.
- Folded at 4111 (UP-039, the change of 3982; read, tests not run),
  §33.1 and §33.4: the window of trains now has a source.
  `changeLogTrainWindow` derives the up-to-52 trains ending at T from
  the entries of `TARWIN-CHANGES.md`, and the build-tool plugin
  `RunningTrain` (`tarwin-update/Plugins/RunningTrain`, tool
  `Sources/tarwin-train-window`) generates `runningTrainWindow` in every
  build of `TarwinUpdate`; `admitRunningBootBlock` judges a block with
  it. **The gap of rule 4 above stands for the linked kernel:** none of
  the three names has a user outside `tarwin-update`, `TarwinUpdate` is
  a SwiftPM build and the kernel image is made by `build-kernel.sh`,
  and `decodeHandoff` still passes a history of one train
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:39`
  to `:41`).

### §34 Conformance and performance — Gap

- The collection and checking harness exists (`conformance/`, see its
  README). It states that host and QEMU results "are not … §34 suite passes".
- §34.1: no suite has run on a reference device. On aarch64, x64 and rv64
  QEMU machines the conformance guest (`conformance/guest`) runs, against
  the kernel packages: 18 of the 21 §32 limit cases
  (`conformance/check-limits-guest.sh`; 19 since 2737, which added
  `limits.threads-default`: the two without a guest case are
  `limits.numa-nodes` and `limits.mappings`), eight Objects and IPC cases
  (`check-objects-ipc-guest.sh`), eight Scheduling cases
  (`check-scheduling-guest.sh`), three Allocator cases
  (`check-allocator-guest.sh`), the seven Memory cases
  (`check-memory-guest.sh`), the GPU cases and Ember on the paravirtual
  GPU (`check-gpu-guest.sh`) and `power.10000-cycles`, and since 2479
  `power.wake` and `power.thermal` (`check-power-guest.sh`). That is emulator evidence about the packages
  linked into a test guest, not the kernel image of
  `tessera/build/tarwin-kernel`, and not a suite pass. Since 2629 the guest also runs five Loader
  and code signing cases (`loader.relocations`, `loader.image-integrity`,
  `loader.page-integrity`, `loader.expiry-revocation`,
  `loader.train-target`; `conformance/guest/Sources/GuestCases/Loader.swift:788`,
  `check-loader-guest.sh`, AC-032) and six Trace cases (see §28;
  `check-trace-guest.sh`, AC-033) on the three machines. Neither script
  was run to a result here at 2679 (see section 28).
  What the Loader cases do not show, by AC-032's
  own statement: the one signed image they judge is an aarch64 image, so
  x64 and rv64 run the admission code over it and no signed image of their
  own target; a page-in is the loader's verification of a frame the case
  owns, with no process or pager. The loader execution probe
  (`tarwin-loader/tests/LoaderExecutionProbe`, outside the guest) does
  judge a signed image of each machine's own target since LD-128: all
  three ISAs ran to their final line on QEMU with the x64 and rv64 images
  made by `probe-fixture`; those two are signed by the kernel's own
  signing code, so only the aarch64 image has an independent signer. No on-target case
  exists for the System calls, Security (probes
  outside the guest, see §25), Devices (read at 2594: there is one,
  `device.dma-isolation`, aarch64 only, see §19; `check-devices-guest.sh`
  needs QEMU 8.0 and was not run here), Storage
  (`check-storage-guest.sh` reads a read-only virtual disk only), Network,
  Hypervisor (`check-guest-entry.sh` runs the stage-two entry diagnostics
  of `tarwin-hv/tests/StageTwoHarness` under emulation; no guest boot),
  and Boot and update suites (the suite names are
  those of §34.1's table, re-read at 2468; the scripts present are the
  `check-*-guest.sh` files of `conformance/`). At 2469 the guest gained
  three Probes cases (`probes.verifier-positive`,
  `probes.verifier-negative`, `probes.hooks`,
  `conformance/guest/Sources/GuestCases/Probes.swift:543`, run by
  `check-probes-guest.sh`): the same kind of emulator evidence, and
  §34.1's "overhead" for Probes has no case.
  §34.1 "continuous coverage-guided fuzzing of the system-call interface
  and of rings, on all three architectures": `conformance/fuzz`
  (`tarwin-fuzz`) has targets for `syscall-entry` and
  `ring-peer`, and since 2475 `hardening` and `panic`
  (`conformance/fuzz/Sources/HardeningFuzz/HardeningFuzz.swift:22`,
  `Sources/PanicFuzz/PanicFuzz.swift:18`), and since 2506 `probe`
  (`Sources/ProbeFuzz/`: signed manifests, native probe images, attachment
  requests, map helpers, rings and hook hits, §27) and since 2522
  `probe-verifier` (`Sources/ProbeFuzz/ProbeVerifierFuzz.swift`, FZ-013:
  term graphs with each forbidden construct of §27.2, held to the
  verifier's refusal and to its worst-case count) and since 2545 `boot`
  (`Sources/BootFuzz/`, FZ-014: the boot information block of Appendix
  A.1, the handoff's memory map, device trees, memory banks and the slot
  variable of §6, over `tarwin-boot`) and since 2576 `update`
  (`Sources/UpdateFuzz/`, FZ-015, following manifest revision 3 and boot
  sets on the EFI system partition since 2592: train manifests, deltas,
  installs through failing stores, downloads over a failing transport,
  and installation onto real slot volumes and a FAT volume under power
  loss, §29). Twelve targets in all
  (its README's table); its one open finding is still the chipset
  watchdog's (§30). **Gap:** it is a host program
  over the packages' public products; its coverage signal is the behavior
  classes a target reports, not compiler edges (decision FZ-002); nothing
  here shows it running continuously or on the three kernel targets.
  §34.2: no gate has been measured against Linux.

- At 2651, the end-to-end boot record: `conformance/e2e/run.sh --record`
  writes `conformance/e2e/boundaries.tsv`, one line a boot with the last
  stage reached and why it went no further. As recorded there: the
  composed kernel started directly reaches `kernel-bootstrap` on aarch64
  and rv64 and ends at `kernel-core` ("chain-ends,
  kernel-composition-partial"), and on x64 stops at `kernel-entry`
  ("kernel-stopped-at-virtual-stage"); through `tarboot` on UEFI, aarch64
  ends at firmware admission ("mandatory-hardware-missing": QEMU's
  machine does not meet section 5.2) and x64 and rv64 have
  "no-kernel-entry-path"; the aarch64 SoC chain reaches
  `kernel-bootstrap`, the rv64 one has no entry path. So no recorded
  boot passes from Tarboot into a kernel that runs a process, which is
  what every suite of §34.2 needs. Not rerun here.

- At 2750 (the change of 2737, authored on 2630). The ring fuzzer holds
  port rings to 64-byte records (`conformance/Sources/RingFuzz/Engine.swift`).
  The acceptance catalogue has one case a row of Appendix B, and
  `decisionCasesTrackTheNormativeAppendixBLog`
  (`conformance/tests/AcceptanceTests/SpecLedger.swift:452`) requires the
  set of `| TW-` rows of section 38 to equal the catalogue's.
  **Gap: it does not at 2750.** The catalogue is
  `(1...35)` (`conformance/Sources/Acceptance/Catalog.swift:77`);
  section 38 has 37 rows, TW-036 and TW-037 having landed at 2716, after
  the change was authored. Counted from the specification by script, not
  by running the test: the expectation `Set(logged) == Set(decisionCases)`
  (`SpecLedger.swift:466`) is false for those two rows, so
  `AcceptanceTests` fails on main until the range is 37. A decision this
  audit adds to Appendix B needs its case in the same change by the
  catalogue's owner; the audit does not edit `conformance/`.

- §34 fuzzing at 2892 (FZ-016, FZ-017, folded at 2904): the fuzzer has a
  thirteenth target, `vmx-guest`
  (`conformance/fuzz/Sources/HypervisorFuzz/VMXGuestFuzz.swift`,
  `VMXGuestModel.swift`), which holds every VM entry of `VMXGuestCpu`
  to a processor model of its own. Its landing records four defects in
  `tarwin-hv` as open findings with replayable seeds
  (`conformance/fuzz/README.md`, "Open findings"). They are §23
  defects found by the harness and not yet fixed at 2904; this audit
  did not replay the seeds.
- At 3525, the end-to-end boot record after the change of 3100 (read,
  not rerun): `boundaries.tsv` has 18 rows. The furthest boots are
  three on aarch64, all ending at `kernel-bootstrap` before
  `kernel-core`: the staged kernel (`:11`), tarboot's raw payload
  (`:12`) and, new, tarboot's UEFI application under an enforcing
  Secure Boot (`:19`, QE-008; section 6 above). The composed kernel's
  `memory` stage is what is credited as `kernel-bootstrap` (QE-010).
  The 2651 entry's conclusion stands: no recorded boot passes from
  tarboot into a kernel that runs a process. Three rows no longer
  describe the tree (`x64 tarboot-uefi`, `x64 secure-uefi` and
  `rv64 soc-chain`, each `no-kernel-entry-path`): section 6 above.

- §34 fuzzing at 3633 (FZ-018, FZ-019, the change of 3610; tests
  run here, `FirmwareFuzzTests`, 4 passed with the one known issue): the fuzzer has fifteen targets. The two new ones are
  over `tarwin-device`'s firmware readers, which §19.1 has the kernel
  run on input from outside: `acpi`
  (`conformance/fuzz/Sources/FirmwareFuzz/AcpiFuzz.swift`, with an AML
  encoder and an evaluator of its own, `AmlWriter.swift`,
  `AmlModel.swift`), which holds `AcpiInterpreter` to the model's value
  and state on a decidable subset and to bounds on arbitrary tables,
  and `pci-config` (`PciConfigFuzz.swift`), a device model that records
  every access `probePciFunction` makes. `acpi` has no open finding;
  `pci-config` has one, the access past a function's configuration
  space recorded under section 19 above. The four `vmx-guest` findings
  of the 2904 entry are still listed as open
  (`conformance/fuzz/README.md:63` to `:66`). Neither target is
  "of the system-call interface and of rings", the fuzzing §34.1 names;
  they are evidence for §19.1 on a host.
- §34 fuzzing at 4111 (FZ-020, the change of 3859; read, not run): the
  fuzzer gained the harnesses `hid` and `input-ring`
  (`conformance/fuzz/Sources/InputFuzz`), which judge `HIDInput`'s
  report-descriptor and report parsing against a reader of their own
  with three verdicts (sound, malformed, undecided), and the Input
  ring's records. No campaign length or finding is recorded for them
  here.

- §34 fuzzing at 4400 (FZ-021, the change of 4349; read, not run): the
  fuzzer gained the harness `virtio-guest`
  (`conformance/fuzz/Sources/VirtioFuzz/`: `RingModel.swift`,
  `Transports.swift`, `Devices.swift`), which plays a dishonest virtio
  device against the guest drivers of `drivers/virtio` (`VirtioGuest`)
  and judges every result with its own account of virtio 1.2: which
  descriptors the device holds, a register model per transport, and its
  own readers of the PCI capability list and of the block, net and
  input configuration. It has one open finding, the transmit header
  recorded under section 21 above; the four `vmx-guest` findings, the
  `pci-config` one and the `hid` one (`field-usages-differ`) are still
  listed as open (`conformance/fuzz/README.md:66` to `:72`). Like the
  targets of 3633 it is not "of the system-call interface and of
  rings"; it is evidence for §25.2's untrusted device on a host.
- Folded at 4484 (AC-038 and AC-039, the change of 4482; read, not
  run). `boot.ab-fallback` of the Boot and update suite has a guest
  case (`conformance/guest/Sources/GuestCases/BootAndUpdate.swift`,
  `conformance/check-boot-guest.sh`): `TarwinBoot`'s slot selection,
  confirmation, arming and refused-boot-set charge (§6.5) on the three
  machines over a 16-byte variable in guest memory that loses power at
  every write. By AC-038's own statement no boot set is loaded and no
  reset occurs, and `boot.rollback`, `boot.recovery`,
  `boot.soft-reboot` and `boot.live-update` have no guest case. The
  host-suite runner now reports a script that exits zero with the words
  NOT RUN in its output as `not-verified` and not as a pass
  (`conformance/Sources/HostSuites/Runner.swift`, AC-039), in
  keeping with §1.4 rule 3 ("No placeholder, stub or hardcoded success
  counts as an implementation").

- At 4943, the end-to-end boot record after the change of 4862 (read,
  not rerun; a rebuild of the rv64 kernel was started for this entry
  and stopped, the machine having 2 GiB of memory free).
  `conformance/e2e/boundaries.tsv` has 18 rows and no boot is further
  than at 3525: the three aarch64 boots of the composed kernel end at
  `kernel-bootstrap` before `kernel-core` (`:11`, `:12`, `:19`).
  **Gap, new (§8.3, §1.4 rule 3):** every boot of the composed kernel
  on x64 and on rv64 is recorded as `kernel-composition-unbuildable`,
  having reached nothing (`:14`, `:15`, `:16`, `:17`, `:20`). The
  e2e README (`conformance/e2e/README.md:196` to `:207`) gives the
  cause: the image links, and the composition's stack-depth check then
  refuses it with `TARWIN-K0002`, because the panic path composed into
  the kernel makes indirect calls and jumps that
  `tessera/build/tarwin-kernel/stack-depth-x64.annotations` and
  `stack-depth-rv64.annotations` (20 and 21 lines, against 47 for
  aarch64) do not state. Section 8 above has the same failure from
  another run ("their stack-depth check fails on `tarwin-panic` and
  `tarwin-trace` symbols"). So at 4943 the kernel builds as the build
  script defines a build on one of the three architectures, and the
  rows `x64 staged-kernel` and `rv64 staged-kernel`, which the 2651
  entry records as reaching `kernel-entry` and `kernel-bootstrap`, are
  lost until the two annotation files state those transfers. The
  README's account of the images with the check answered by `true`
  (rv64 through OpenSBI and tarboot's raw payload to the kernel's
  `memory` stage; x64 staged stopping at the `virtual` stage; x64
  through tarboot's UEFI application not observed that far) is the
  change's, "never recorded", and is not evidence here. What the
  change adds to the tree is the path: rv64 `soc-chain` and x64
  `tarboot-uefi` and `secure-uefi` are no longer
  `no-kernel-entry-path` (the three rows the 3525 entry called out of
  date); `rv64 tarboot-uefi` and `rv64 secure-uefi` still are. The
  three `signed-w0` rows are `kernel-image-unbuildable`: the stage-0
  kernel object's fixed source list does not name a file `TarwinMM`
  now needs (`README.md:217` to `:221`). The conclusion of 2651
  stands: no recorded boot passes from tarboot into a kernel that runs
  a process.
- At 4943: section 38 of the specification has 44 rows after TW-044
  and the acceptance catalogue's decision cases are `(1...39)`
  (`conformance/Sources/Acceptance/Catalog.swift:77`), so the
  expectation of `decisionCasesTrackTheNormativeAppendixBLog` the 2750
  entry describes is false for TW-040 to TW-044. Counted from the two
  files, not by running the test; the catalogue is its owner's to
  extend.

- Folded at 5259 (AC-040, the change of 5216; read, not run: the check
  boots QEMU machines). §34.1's System calls suite ("every call with
  valid and invalid arguments") has its first cases on target:
  `conformance/check-syscalls-guest.sh` boots the conformance guest on
  aarch64, x64 and rv64 with `syscall.valid-index` and
  `syscall.invalid-index`
  (`conformance/guest/Sources/GuestCases/Syscalls.swift`), which enter
  every call of the generated table through `dispatchCall` with the
  `tarwin-syscall` providers and `TarwinCallKernel` composed into the
  guest image. `conformance/syscall-boundary.tsv` records what passes:
  14 calls under each key (`Event.create`, `EventPair.create`,
  `Handle.close`, `closeMany`, `duplicate`, `info` and `replace`,
  `Object.signal`, `Object.wait`, `Process.current`, `Sync.requeue`,
  `wait32`, `wait64` and `wake`). **Gap, as recorded by the change:**
  the other 162 calls of the table are served by no provider of the
  image and are reported `not-composed`, a failing outcome, so the
  suite's verdict is FAIL; the script fails only on a regression
  against the record. The cases enter the dispatcher in a privileged,
  untranslated image, not through the trap from user mode (that path
  stays with `tarwin-syscall/tests/UserTrapProbe`), and the image is
  the conformance guest, not the composed kernel of
  `tessera/build/tarwin-kernel`.
  **Update (AC-041):** the image now also composes the thread, process
  and job providers that need no image or address space, so 35 calls
  pass under each key: the 14 above and `Thread.create`, `start`, `id`,
  `current`, `setQos`, `setRealtime`, `kill`, `exit`, `yield`, `sleep`,
  `tlsBase` and `setTlsBase`, `Process.exit`, `kill`, `suspend` and
  `resume`, `Job.create`, `setPolicy`, `kill`, `freeze` and `thaw`
  (`Syscalls.swift`, `taskCallExecuted` and `taskCallRejected`; each
  scenario in a kernel of its own, the scheduler's side a recording
  model). **Gap:** the other 146 calls of the 181-call table remain
  `not-composed`, among them `Object.info`, `Object.setName`,
  `Process.create` and `Process.start` of sections 9 and 11; the
  acceptance inventory had fallen five stream calls behind the
  generated table, so the scoring test could not read a capture until
  it was brought level.
  **Update (AC-042, EX-163):** `Object.info` and `Object.setName` are
  composed, so 37 calls pass under each key and 144 remain
  `not-composed`. `Object.info` answers the `Job`, `Process` and
  `Thread` records from the task space
  (`tarwin-syscall/providers/Sources/TarwinCallKernel/TaskInfo.swift`);
  the scheduler's and memory package's figures in them come from the
  image's recording model, not from a scheduler or a memory manager.
  **Gap:** no composition outside tests and this image conforms to
  `TaskUsageMachine`, and nothing calls `KernelTaskSpace.setFootprint`,
  so in the linked kernel a job's `residentBytes` and its memory limit
  have no input yet.
  Read against its sources at 7431; it stands: `TaskUsageMachine` is
  named by `TaskInfo.swift`, the guest's
  `conformance/guest/Sources/GuestCases/Syscalls.swift` and a test
  host only. The guest was not built or run here, so the counts of 37
  and 144 are the change's own.
  **Update at 7531 (the change of 7515, no decision row; read, not
  run):** the image also composes the port, signal-observer and timer
  calls of `tarwin-ipc/kernel` (`TarwinIPCKernel`, with
  `TarwinIPCObservers`) over its port, observer and timer spaces, so
  46 calls pass under each key (`conformance/syscall-boundary.tsv` has
  92 rows): the 37 above and `Object.waitAsync`, `Port.create`, `post`,
  `wait` and `cancel`, `Timer.create`, `set`, `setPeriodic` and
  `cancel`. 135 of the 181 calls of the generated table
  (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`) remain
  `not-composed`; `Port.enter` is one of them because the image has no
  Memory object for a ring (`conformance/guest/README.md`, "The System
  calls cases"). This is the first run on the three targets of sections
  16.3, 9.6 and 17.2's calls through the dispatcher. What it does not
  show: the timer cases set the case's own clock word and call the
  shard's firing themselves (`Syscalls.swift:636`, `timerInterrupt`;
  `world.clock`), so no machine timer interrupt and no clock of section
  17.1 is involved, and the scheduler's side is still the recording
  model. The counts are the record's, compared here with the file at
  7514 by script: nine symbols added, none removed.

- §34 fuzzing at 5363 (FZ-023, the change of 5302; read, not run): the
  fuzzer gained the harness `nvme-controller`
  (`conformance/fuzz/Sources/NvmeFuzz/NvmeControllerFuzz.swift:16`,
  `NvmeDevice.swift`, `NvmeSeeds.swift`; registered at
  `Sources/FuzzTargets/Targets.swift:28`), which plays a dishonest NVM
  Express controller and a dishonest block client against
  `drivers/nvme`'s `NVMeDriver` and judges every register access,
  memory access and command with a model written from NVM Express
  Base 2.0 and the NVM Command Set 1.0. It lists no open finding
  (`conformance/fuzz/README.md`, "Open findings": the four `vmx-guest`
  ones, `pci-config`, `hid` and `virtio-guest` are still open). Like
  `virtio-guest` it is evidence for §25.2's untrusted device and for
  §19.5's block records on a host; it is not fuzzing "of the
  system-call interface".

- §34.1 at 5719 (the changes of 5684 and 5664; read, not run). The
  conformance guest has a seventh Trace case, `trace.debug-dump`
  (`conformance/guest/Sources/GuestCases/TraceDump.swift:330`), run by
  its own script on the three QEMU machines with an NVMe, a virtio
  block and a UFS disk (`conformance/check-dump-guest.sh`, QEMU 8.2 or
  later) and judged on the host from the disk images; see §28.4 rule 3.
  The host-suite registry gained `device.restart-paths`
  (`conformance/Sources/HostSuites/Registry.swift:757`), the tests of
  `tarwin-device/restart-paths`, in the devices suite. Neither changes
  the status: the case runs package code the guest composes, not a
  kernel, and the suite of section 19 still has no run on a booted
  kernel.
- Folded at 6370 (the change of 6210; read, not run), §34.1. The
  host-suite registry (`conformance/Sources/HostSuites/Registry.swift`)
  went from 251 to 261 entries, 95 of them scripts. Added:
  `fuzz.nvme`, `fuzz.tvmm`, `memory.ports`, `power.hosted-clocks`,
  `power.ports`, `syscall.streams`, `probe.aarch64.lpa2-translation`,
  `probe.rv64.shootdown`, `probe.x64.shootdown` and
  `probe.time.x64-reference-timer`. Checked by script at 6370: every
  package under `tessera-packages/tarwin` that has a test target is
  registered, and one probe script is not:
  `tarwin-mm/ports/tests/UserTranslationsProbe/run.sh` (added by the
  change of 6310, after the registry's). These are still host suites
  and probes of package code; the status of the section, no suite run
  on a booted kernel, does not change.

- Folded at 6700 (the changes of 6529 and 6642; 6529 read, not run),
  §34.1.
  - `conformance/e2e/run.sh` now works from its own directory
    (`:43`) and gives every verdict through one function that first
    checks the source tree is still there (`tree_held`, `:44`;
    `verdict`, `:50`): a run whose tree went away under it (a Cairn
    workspace whose daemon restarted) ends with status 2 and records
    nothing, where before a producer that failed for that reason was
    scored as a boot that went no further
    (`conformance/e2e/README.md:236`). This bears on the rows of
    `boundaries.tsv` the entries above quote: a row recorded before
    6529 on such a workspace may state a failure of the tree rather
    than of the boot. No row changed with 6529, and none was rerun
    here.
  - The host-suite registry has the same 261 entries; the entry of
    `check-probes-guest.sh` now relates ten more cases
    (`conformance/Sources/HostSuites/Registry.swift:681` to `:687`),
    the on-target Probes cases recorded in section 27. With them the
    guest has a case for every Probes key of §34.1 except
    `probes.signed-native` and `probes.resource`; "overhead" still has
    no on-target case.

- Folded at 7069 (the changes of 6763, 7025 and 7059; read, the e2e
  run not made here), §34.1.
  - The host-suite registry
    (`conformance/Sources/HostSuites/Registry.swift`) has 262 entries,
    96 of them scripts: one more than at 6700, `probe.x64.idle-wait`
    (`:1081`, AX-056, section 26). Not registered, added since: the
    tests of `drivers/usb-audio` (7059) and of `tarwin-sched/ports`
    (6873). Those of `drivers/usb-serial` and
    `tarwin-gpu/gpu-memory` and the probes
    `tarwin-power/power-ports/tests/HaltIdleProbe/run.sh` and
    `tarwin-mm/ports/tests/UserTranslationsProbe/run.sh` are still not
    registered.
  - `conformance/e2e` (7025): the harness now reads a fifth stage word
    of the kernel, `scheduled`, and boots tarboot's UEFI application
    on rv64 as well. Three rows of `boundaries.tsv` changed (compared
    with the file at 7024). aarch64 `secure-uefi` went from
    `chain-ends` to `kernel-stopped-at-memory-stage`: through UEFI the
    kernel publishes `memory` and never `scheduled`, because its
    scheduler stage finds the interrupt controller in a device tree
    and a UEFI handoff carries ACPI tables and none
    (`conformance/e2e/README.md:167` to `:176`). rv64 `tarboot-uefi`
    and `secure-uefi` went from `no-kernel-entry-path` to
    `kernel-composition-unbuildable`: the application exists and there
    is no composed rv64 kernel to give it. aarch64 `staged-kernel` and
    `soc-chain` keep their rows, and the stage they reach is now
    `scheduled` (`README.md:183`, `:196`).
  - **Gap, made visible by the record (§6.1, §19.1):** the linked
    aarch64 kernel goes one stage less far when it is booted the way
    §6.2 boots a UEFI platform than when it is entered with a device
    tree. The repair is the composition owner's (the interrupt
    controller from the ACPI MADT).
  - The record still says x64 and rv64 do not compose (the stack-depth
    check, `TARWIN-K0002`; `README.md:207`). Neither was built here.
    The aarch64 image was built here at 7069 and composes partially
    (section 8). No boot reaches `kernel-core`, and no conformance
    suite runs on a booted kernel: the status of the section does not
    change.

- Folded at 7266 (the changes of 7133 and 7244; read, not run), §34.1.
  - The fuzzer gained the harness `tvmm-migration` (FZ-026;
    `conformance/fuzz/Sources/TvmmFuzz/MigrationFuzz.swift:25`,
    `MigrationReference.swift`, `MigrationSeeds.swift`; registered at
    `Sources/FuzzTargets/Targets.swift:29`; three tests in
    `tests/TvmmFuzzTests/TvmmMigrationFuzzTests.swift`, under the
    registry's `fuzz.tvmm`). See section 24. Like the other device and
    monitor targets it is not fuzzing "of the system-call interface
    and of rings".
  - The `pci-config` finding (`access-outside-configuration-space`) is
    no longer listed: the defect was closed in `tarwin-device` at
    6268 (section 19, the entry folded at 6370) and the harness now
    follows it (`tests/FirmwareFuzzTests/FirmwareFuzzTests.swift:8`,
    an empty known set). This supersedes "`pci-config` ... still
    open" in the entries of 4111, 4400 and 5363 above. Eight findings
    are listed (`conformance/fuzz/README.md:73` to `:80`): four of
    `vmx-guest`, `hid`, `virtio-guest` and two of `tvmm-nat`.
  - The host-suite registry still has 262 entries, 96 of them
    scripts: the tests added by 7073, 7088, 7118, 7146 and 7253 run
    under entries that name their packages' test targets, and
    nothing was added for them.

  - **Update at 7724 (the changes of 7582 and 7714; read, not
    run):**
    - The fuzz harness gains the target `tvmm-fs` (FZ-027), under
      the registry entry `fuzz.tvmm`. Ten findings are now listed
      (`conformance/fuzz/README.md:74` to `:83`): the eight above and
      two of `tvmm-fs`, recorded in section 24. Like `tvmm-block` it
      is not fuzzing "of the system-call interface".
    - The host-suite registry has 269 entries, 98 of them scripts
      (7714 added seven): `drivers.usb-audio`, `drivers.usb-serial`,
      `gpu.memory`, `scheduling.ports`, `scheduling.kernel`, and the
      probes `tarwin-mm/ports/tests/UserTranslationsProbe/run.sh` and
      `tarwin-power/power-ports/tests/HaltIdleProbe/run.sh`. This
      supersedes "Not registered" for `drivers/usb-serial`,
      `tarwin-gpu/gpu-memory` and the two probes in the entries
      above. Not registered, added since: the tests of
      `tarwin-device/device-memory` (7672). The tests added by 7535,
      7551, 7561, 7622 and 7691 run under entries that name their
      packages' test targets.
    - At 7798 the registry still has 269 entries (no change of 7725
      to 7798 touched it). Not registered, added since: the tests of
      `drivers/usb-bluetooth` (7775); those of
      `tarwin-device/device-memory` still are not. The tests added by
      7753, 7770 and 7774 run under `loader.core`, the entry with the
      filter `TarwinUpdateTests`, and `device.core`.
    - At 7912 the registry still has 269 entries. The conformance
      guest gained the case `trace.stop-all` (7877, OB-072; section
      28), which `conformance/check-stop-guest.sh` runs with LLDB;
      the script is in no entry of the registry, so the catalogue's
      `trace.stop-all` still rests there on the three host entries
      that name it as a related case (`Registry.swift:471`, `:572`,
      `:1127`). `trace.release-no-debugger` has no guest case.
    - At 8116 the registry still has 269 entries (no change of 7913
      to 8116 touched it). Not registered, added since: the probes
      `tarwin-mm/ports/tests/UserTranslationsProbeRv64/run.sh` and
      `UserTranslationsProbeX64/run.sh` (7913, 8086), beside the aarch64
      probe, which is registered (`Registry.swift:1304`). The
      end-to-end boots gained two configurations (7934):
      `conformance/e2e/boundaries.tsv` records `aarch64 preempt-probe`
      and `aarch64 panic-probe` as reaching `kernel-bootstrap` with the
      reason `chain-ends`, which the README has mean that the composed
      kernel's two threads that never yield were each preempted by the
      timer (§12.9, §17) and that the kernel took its fault, was reset
      and recovered its own panic record (§30.1, §28.4). This is the
      first on-target evidence for those clauses from the linked
      kernel rather than from a conformance image; it is aarch64 only
      (the x64 and rv64 rows of the file are still
      `kernel-composition-unbuildable`), and it was read, not run here.

### §35 Diagnostics — Partial

- Every code is catalogued with its response
  (`conformance/Sources/Acceptance/DiagnosticDefinitions.swift`).
- Run-time reporting of a code with its subject and detail through the
  kernel log ring, including `TARWIN-D0002`'s cause:
  `tarwin-trace/Sources/TarwinTrace/DiagnosticReport.swift`.
- `TARWIN-K0001` and `TARWIN-K0003` are produced by `tarwin-kernel-check`
  (`kcore/Sources/tarwin-kernel-check/main.swift`, see §8), run on the
  packages §8 lists and not on the linked kernel image. `TARWIN-K0002`: the
  per-architecture stack-depth tools, likewise not run on the linked image.
- `TARWIN-B0001` to `-B0004` are raised and printed by `tarboot` (see §6).
  `TARWIN-P` codes: the causes are defined in
  `tarwin-panic/Sources/TarwinPanic/PanicCause.swift`, but the linked
  kernel raises none (it halts; see §30).
- Gap: `TARWIN-D0001` to `-D0003` appear almost only in the catalogue: the device
  paths do not yet call the report.
- Reports from the detecting packages' own values, logged through
  `KernelLog`: `tarwin-trace/observe/Sources/TarwinObserveSites/Diagnostics.swift`
  (`DeviceDiagnostic` to `TARWIN-D0001`, `-D0002` with cause and `-D0003`;
  `DispatchResult.terminateBadOrigin` to `TARWIN-S0001`; `PanicCause` to its
  `TARWIN-P` code; OB-046). **Gap:** no booted image constructs a
  `KernelLog`, so the trap path, the device restart path and the panic path
  do not call these yet. `TARWIN-S0002`, `-S0003`, `-S0004`, `-S0010` and
  `-H0001` are reported from the security, memory and hypervisor packages'
  outcomes in
  `tarwin-trace/observe/Sources/TarwinObserveSites/SecurityDiagnostics.swift`
  (OB-049), with the same gap: the page-in, mapping, entitlement, jetsam
  and hypervisor paths of a booted image do not call them.
- Read at 2464, **Gap:** this holds for every run-time code, not only the
  `D` ones. `TarwinDiagnosticReport` and `KernelLogProducer.report`
  (`tarwin-trace/Sources/TarwinTrace/DiagnosticReport.swift:33`, `:133`)
  are constructed and called only in tests. The outcomes exist where the
  rules are (`terminateBadOrigin` for `TARWIN-S0001`,
  `tarwin-syscall/Sources/TarwinSyscall/Dispatch.swift:31`; the DMA fault
  cause for `TARWIN-D0003`,
  `tarwin-device/Sources/TarwinDevice/DriverRestart.swift:35`), but no
  `TARWIN-S`, `-D` or `-H` code reaches the kernel log from them.

### §36 Implementation plan — Partial

- §36.1: every named package exists. "LibTessera's native backend" is
  `libtessera/` here over `tessera-packages/libtessera/app/Backend/Tarwin`.
- §36.1 "no package depends on a higher layer": closed at 2635 (MM-194).
  `tarwin-mm/Package.swift:11` depends on `kcore` only; the Memory system
  calls are the nested package `tarwin-mm/calls` (`TarwinMMCalls`, over
  `tarwin-mm`, `tarwin-object` and `tarwin-syscall`, so layer 4 by
  TW-024). Rechecked at 2645 on the dependencies of every `Package.swift`
  under `tarwin/` outside `drivers/`, `conformance/` and test folders: no
  library target of a named package depends on a higher layer. The
  upward references left are in test targets (`tarwin-hv` to `tvmm`,
  `tarwin-hv/Package.swift:15`; `tarwin-power` to `tarwin-trace`,
  `tarwin-power/Package.swift:113`), and `tarwin-power`'s new
  `TarwinPowerHosted` target (2627) depends on `tarwin-arch-hosted`, a
  layer 0 package. The history of the gap follows.
- §36.1, checked on every top-level
  `Package.swift` at 2422. **Gap, until 2635:** `tarwin-mm` (layer 1) depends on
  `tarwin-object` (layer 2) and `tarwin-syscall` (layer 3) in its library
  target (`tarwin-mm/Package.swift:8`, `:10`). The other upward references
  are test-only: `tarwin-hv` to `tvmm` (`tarwin-hv/Package.swift:13`,
  stated there) and `tarwin-power` to `tarwin-trace` (test target
  `TarwinPowerCallsTests`). Rechecked on every `Package.swift` at 2471: unchanged
  (`tarwin-mm/Package.swift:8`, `:10`; `tarwin-power/Package.swift:37` is
  in the test target).
  Rechecked at 2593 on every `Package.swift` of the kernel packages,
  the packages nested in them included (`tarwin-ipc/kernel`,
  `tarwin-syscall/providers`, `channel-calls` and `first-entry`,
  `tarwin-security/hosted` and `random`, `tarwin-loader/w0`,
  `tarwin-probe/compiler`, `tarwin-trace/observe`, `export` and
  `debug-image`): the gap is unchanged and still the only one
  (`tarwin-mm/Package.swift:8` declares `tarwin-syscall` and
  `tarwin-object`, `:10` uses both in the library target). Test-only
  upward references: `tarwin-hv` to `tvmm` (`tarwin-hv/Package.swift:15`,
  used at `:32`), `tarwin-power` to `tarwin-trace`
  (`tarwin-power/Package.swift:18`, used only by `TarwinPowerCallsTests`),
  `tarwin-update` to `trfs` and `tarboot` (`tarwin-update/Package.swift:9`,
  `:10`, used at `:26`, `:27`). A nested package sits by TW-024 in the
  layer of what it depends on, not of the folder that holds it:
  `tarwin-syscall/channel-calls` depends on `tarwin-ipc`
  (`Package.swift:10`) and `tarwin-security/random` on `tarwin-loader`
  (`Package.swift:12`), both of layer 3, and `tarwin-trace/observe` on
  layers 4 and 5.
- Packages the table did not name, with what each depends on:
  `tarwin-panic` (kcore), `tarwin-update` (`tarwin-boot`; `trfs` only in
  its test target, `tarwin-update/Package.swift:20`), `tarwin-image`
  (`tarboot`, `tarwin-boot`, `tarwin-loader`, `tarwin-security`),
  `tarwin-task` (none of the kernel packages; on macOS the hosted gate
  `tarwin-syscall/hosted`, `tarwin-task/Package.swift:51`), `tarwin-arch-hosted`
  (kcore), the composition `tessera/build/tarwin-kernel` (all of them) and
  the user-space `drivers/`. §36.1 now states the rule for such packages
  (decision TW-024).
- §36.2: no milestone exit has been met. W0 ("`tarboot`; boot on QEMU
  aarch64; memory, allocator, scheduler on one CPU; early console"; exit
  "Boots to a kernel shell-free self-test on QEMU"): `tarboot` boots a
  signed §6.3 set to kernel entry on QEMU aarch64 with a test kernel (§6),
  and the linked Tarwin image, as the kernel of such a set, is measured,
  placed and entered by `tarboot` and reaches its established stage at its
  drawn virtual base on QEMU 10.1 (`tarboot/soc/qemu/tarwin.sh`, decisions
  BO-063 to BO-065; run with a partial composition of the image, without
  the hypervisor and network modules). Since 2604 the image goes one
  stage further when staged directly: its memory stage starts the page
  allocator and moves the boot processor to placed stacks (IM-017,
  IM-018; §14, §7.6). **Gap:** that stage has not been shown through
  `tarboot`: `tarwin.sh` accepts stage 3 only (`tarwin.sh:43`) and was
  not changed with the kernel, so at 2620 the W0 path either fails on a
  kernel that publishes stage 4 or passes on one that halted after
  stage 3 (Overall 1; not rerun here). And `build-kernel.sh aarch64`
  fails `TARWIN-K0002` on the recursion the memory stage brought in
  (Overall 1). (Closed at 2746: the partial aarch64 build passes
  the stack check and boots to the memory stage, Overall 1; the full
  build still fails on `TarwinNet`.) Missing for the exit: the kernel heap and the
  scheduler started in it, and a self-test; the boot ends in `archIdle`
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:275`).

### §37 Appendix A: layouts — Mechanism

- A.1: `tarwin-boot/Sources/TarwinBoot/BootInfo.swift`. A.3:
  `tarwin-syscall/Sources/TarwinABI/Registers.swift`. A.4:
  `tarwin-ipc/Sources/TarwinIPC/Ring.swift`. A.5:
  `trfs/Sources/TarwinFsWire/Record.swift` (see §20 for the open check).
- Read field by field at 2462. A.1: every offset of the table is in
  `packedBootWord` (`tarwin-boot/Sources/TarwinBoot/BootInfo.swift:109`;
  magic, train and revision in the first word, slot at most 2 and
  security bits 5 to 7 refused at `:105`); the eleven memory-map types in
  table order are `PhysicalMemoryMapKind`
  (`tarwin-mm/Sources/TarwinMM/PhysicalMemoryMap.swift:6`), 32-byte
  entries `tarwin-boot/Sources/TarwinBoot/MemoryMap.swift:24`. A.4: magic,
  version and the eight index and idle offsets
  `tarwin-ipc/Sources/TarwinIPC/Ring.swift:3`, entries at 4,096 `:13`,
  entry size 64 or 128 `:23`.
- A.4 ("Indices are free-running 32-bit counters ... wraps modulo 2^32",
  TW-033): `tarwin-ipc` compares indices by 32-bit difference
  (`ringProducerValid`, `ringConsumerValid` in
  `tarwin-ipc/Sources/TarwinIPC/Ring.swift`; the endpoint in
  `RingEndpoint.swift`; packet retirement in `CompletionPort.swift`,
  `acknowledgeConsumed`) and has no terminal state (IP-059, host evidence
  `tarwin-ipc/tests/TarwinIPCTests/RingIndexWrapTests.swift`). **Gap:** the
  `exhausted` cases of `RingStep` and `SubmissionStop` are never produced
  but stay declared until their last users stop naming them
  (`drivers/input/Sources/HIDInput/InputRing.swift`,
  `drivers/usb/Sources/UsbDeviceRing/Session.swift`,
  `conformance/Sources/RingFuzz/Engine.swift`,
  `libtessera/app/Backend/Tarwin/ring-backend/Sources/LibTesseraPortRings/NativePortRing.swift`).
- A.2: the regions are `userRegion`
  (`tarwin-mm/Sources/TarwinMM/Mapping.swift:5`); image placement is
  `ImagePlacementSpace`
  (`tarwin-loader/Sources/TarwinLoader/ImagePlacement.swift:26`), which
  refuses a draw among fewer than 2^28 positions (`:3`, `:68`; §13.9).
  The specification was corrected at 2462 (TW-030): A.2 gave images
  `2^32` to `2^40`, which cannot hold the 2^28 page-aligned positions
  §13.9 requires (2^42 bytes at 16 KiB, 2^40 at 4 KiB); the boundary is
  now `2^43`. `userRegion` follows it since MM-192
  (`imageRegionBase`, `ordinaryMappingRegionBase`,
  `ordinaryMappingRegionEnd`, `tarwin-mm/Sources/TarwinMM/Mapping.swift:5`),
  so `ImageReservations` accepts every position of the loader's draw
  (`tests/TarwinMMTests/ImageReservationTests.swift`,
  `imageRegionHoldsEveryPositionOfTheImageDraw`). To verify: the two
  composed in one kernel; only
  `tarwin-loader/w0/Sources/TarwinW0Verify/UserPlacement.swift:61`
  constructs `ImagePlacementSpace`.
- Recounted by script at 6511 (the changes of 6381, 6421, 6440 and
  6445; read, not run), §34.1 and §34 fuzzing.
  - The fuzzer gained the harness `tvmm-nat` (FZ-025;
    `conformance/fuzz/Sources/TvmmFuzz/NatGuestFuzz.swift`,
    `NatHostModel.swift`, `NatJudge.swift`; listed at
    `conformance/fuzz/README.md:33`), which plays the guest and the
    host's sockets against `TvmmNat` and judges every socket call and
    every frame with a reference written from VM-048, RFC 1122 and
    RFC 2131. It has two open findings, recorded in section 24. Like
    `tvmm-block` it is evidence about the monitor of section 24
    against a hostile guest, on a host; it is not fuzzing "of the
    system-call interface".
  - The host-suite registry
    (`conformance/Sources/HostSuites/Registry.swift`) is byte for byte
    the file of 6370: 261 entries, 95 of them scripts. Not registered,
    added since: the tests of `drivers/usb-serial` (6421) and of
    `tarwin-gpu/gpu-memory` (6445), and the probe
    `tarwin-power/power-ports/tests/HaltIdleProbe/run.sh` (6440; its
    host tests are in `power.ports` through the package's filter).
    `tarwin-mm/ports/tests/UserTranslationsProbe/run.sh` is still not
    registered. The status of the section does not change.


### §38 Appendix B: decisions — Mechanism

- TW-023 (Swift only) holds for the kernel packages. TW-002 is superseded.
- Train-specific choices are in [decisions.md](decisions.md).
- **Gap, §1.4 rule 1 ("record the choice in `docs/decisions.md` in the
  format of Appendix B"), counted by script at 3717.**
  [decisions.md](decisions.md) has 1,659 distinct identifiers. Nine
  packages keep a `decisions.md` of their own, and 176 decisions in
  seven of them are in no row of `docs/decisions.md`: all 49 of
  `tarwin-panic/decisions.md` (PN), all 20 of `tarwin-sync` (SY), all 3
  of `tarwin-task`, 31 of the 79 of `tarwin-power` (PW-049 on, which
  includes PW-072 to PW-079 of section 26), 29 of the 54 of
  `tarwin-trace`, 27 of the 34 of `tarwin-syscall` and 17 of the 18 of
  `tarwin-object`; `tarwin-probe` and `tarwin-update` repeat every row
  centrally. `tarwin-boot/decisions.md` is a list of four "proposed
  decisions for the train ledger" with no identifiers and not in the
  table format. Four identifiers are each on two rows of
  `docs/decisions.md`: AR-045 (`:1293`, `:1295`) and SY-001 (`:259`,
  `:315`) name two different decisions each, and the central SY-001 is
  neither the SY-001 of `tarwin-sync/decisions.md`; EX-106 (`:560`,
  `:578`) and SY-005 (`:512`, `:514`) are the same row twice. An entry
  of this ledger that cites one of those four, or a PN, SY or late PW
  identifier, is therefore citing a package file or an ambiguous row.
  The records are their writers' to merge; `docs/decisions.md` is not
  this audit's file.
- **Recounted by script at 6370.** `docs/decisions.md` has 1,841
  distinct identifiers. 218 decisions of package files are in no row
  of it: all 55 of `tarwin-panic/decisions.md`, all 20 of
  `tarwin-sync`, all 3 of `tarwin-task`, 46 of the 94 of
  `tarwin-power` (PW-049 to PW-094), 39 of the 46 of `tarwin-syscall`,
  35 of the 60 of `tarwin-trace`, 19 of the 20 of `tarwin-object` and
  one of the 40 of `tarwin-probe` (PR-046); `tarwin-update` repeats
  all 44 of its rows centrally. The same four identifiers are on two
  rows each (AR-045 at `:1305` and `:1307`, EX-106 at `:560` and
  `:578`, SY-001 at `:259` and `:315`, SY-005 at `:512` and `:514`).
  The count of 176 above was 3717's.
- **Recounted by script at 6511.** `docs/decisions.md` has 1,854
  distinct identifiers. 220 decisions of package files are in no row
  of it: the 218 of the count at 6370 and PW-095 and PW-096 of
  `tarwin-power/decisions.md` (96 rows, 48 of them only there). The
  same four identifiers are on two rows each (AR-045 at `:1306` and
  `:1308`, EX-106 at `:560` and `:578`, SY-001 at `:259` and `:315`,
  SY-005 at `:512` and `:514`).

- **Recounted by script at 6700.** `docs/decisions.md` has 1,856
  distinct identifiers (AH-057 and LT-033 added since 6511, none
  lost). 221 decisions of package files are in no row of it: the 220
  of the count at 6511 and PR-047 of `tarwin-probe/decisions.md` (41
  rows, two of them only there). The same four identifiers are on two
  rows each, at the lines given at 6511.

- **Recounted by script at 7069.** `docs/decisions.md` has 1,932
  distinct identifiers: none of the 1,856 of 6700 was lost and 76 were
  added (AA-060, AA-061, AH-058, AX-056, BO-077, BO-078, DV-107,
  GP-056, IP-078, KC-027, LD-140, NET-059, NET-060, PD-078 to PD-083,
  PW-049 to PW-100, TS-133 to TS-135, UP-045, VM-053). The change of
  6985 mirrored `tarwin-power/decisions.md` whole (100 rows, none
  only there now), which takes 48 from the count of package-only
  decisions: 173 decisions of package files are in no row of the
  central file (all 55 of `tarwin-panic`, all 20 of `tarwin-sync`,
  all 3 of `tarwin-task`, 39 of the 46 of `tarwin-syscall`, 35 of the
  60 of `tarwin-trace`, 19 of the 20 of `tarwin-object`, 2 of the 41
  of `tarwin-probe`; `tarwin-update` repeats all 45 of its rows). The
  same four identifiers are on two rows each (SY-001 at `:259` and
  `:315`, SY-005 at `:512` and `:514`, EX-106 at `:560` and `:578`,
  AR-045 at `:1307` and `:1309`).

- **Recounted by script at 7266.** `docs/decisions.md` has 1,944
  distinct identifiers: none of the 1,932 of 7069 was lost and 12
  were added (AR-065, AX-057, FZ-026, LT-034, LT-035, NET-061,
  NET-062, PD-084, PW-101 to PW-104). `tarwin-power/decisions.md`
  has 104 rows, all in the central file, so the count of
  package-only decisions is unchanged. The same four identifiers are
  on two rows each, at the same lines.

- **Recounted by script at 7347.** `docs/decisions.md` has 1,947
  distinct identifiers: none of the 1,944 of 7266 was lost and three
  were added (AH-059, DV-108, DV-109).

- **Recounted by script at 7531.** `docs/decisions.md` has 1,955
  distinct identifiers: none of the 1,947 of 7347 was lost and eight
  were added (AC-042, LD-141, LT-036, ST-067, UP-046 by 7431; TS-136,
  TS-137, VM-054 since).

- **Recounted by script at 7724.** `docs/decisions.md` has 1,962
  distinct identifiers. Of the 1,955 of 7531, two were lost: LT-034
  and LT-035, removed by the push that landed as 7582 (a change of
  `conformance/fuzz`; see "Editing this file") and still cited by
  `libtessera`'s sources and by this file. Nine were added: AH-060,
  DV-110, DV-111, FZ-027, IP-079, MM-215, MM-216, NET-063, ST-068.
  **Gap:** Appendix B's file lacks two rows the sources rely on until
  their owner puts them back.

- **Recounted by script at 7798.** `docs/decisions.md` has 1,968
  distinct identifiers: none of the 1,962 of 7724 was lost (the push
  that landed "merged" as 7775 kept every row) and six were added:
  DV-112, LD-142, PD-085 to PD-088. LT-034 and LT-035 are still
  missing. UP-047 (7770) is a row of `tarwin-update/decisions.md`
  only. The specification's own table gained TW-049 and has 49 rows.

- **Recounted by script at 7912.** `docs/decisions.md` has 1,971
  distinct identifiers: none of the 1,968 of 7798 was lost (7857 and
  7877 landed "merged") and three were added: AH-061, NET-064,
  VM-055. OB-069 to OB-072 (7877) are rows of
  `tarwin-trace/decisions.md` only. LT-034 and LT-035 are still
  missing.

- **Recounted by script at 8116.** `docs/decisions.md` has 1,979
  distinct identifiers. Nine were added: AA-062, AH-062, DV-113,
  DV-114, GP-057, LT-037, MM-217, ST-069, VM-056. **One was lost:**
  AH-061 (the hosted machine's secure element, added by 7856) is in
  the file at 7968 and not at 8015; the change of 8015 (VM-056, tvmm)
  dropped the row, and it has not come back by 8116. The code it
  describes is unchanged
  (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/SecureElement.swift`),
  so the decision now has no row: §1.4 rule 1 ("record the choice in
  `docs/decisions.md`") is not met for it until the owner of
  `tarwin-arch-hosted` writes it again. LT-034 and LT-035 are still
  missing.

- **Recounted by script at 8240.** `docs/decisions.md` has 1,985
  distinct identifiers: none of the 1,979 of 8116 was lost (8166 and
  8221 landed "merged" and kept every row) and six were added:
  BO-079, IP-080, NET-065, TS-138, UP-047, UP-048. UP-047, a row of
  `tarwin-update/decisions.md` only since 7770, came with 8166.
  AH-061 is still missing, so the gap of the count at 8116 stands,
  as do LT-034 and LT-035.

## Boundary protocols and what conforms to them

Read at main sequence 2449; the table was made again by script at 3717
(see the end of this section). A kernel package states what it needs from the
machine or from the rest of the kernel as a public protocol: a platform, a
register block, a call context. A rule that ends at such a protocol runs in
a kernel only when something there conforms to it. Method: every
`public protocol` in the sources (not tests, tools, hosted variants or
benchmarks) of the kernel packages was collected, then every `struct`,
`class`, `enum`, `actor` and `extension` declaration under
`tessera-packages/tarwin` and `tessera-packages/tessera/build` was searched
for the name in its inheritance clause. A protocol is placed in the first
column that applies. "In a kernel or package source" counts a conformer in
`tessera/build/tarwin-kernel` or in any package's own sources, which can be
an adapter in the same package; those 36 were not examined further and are
given as a count. "On-target evidence only" is the conformance guest, a
probe under a `tests/…Probe` folder run on QEMU, or the W1 bootstrap
(`tessera/build/tarwin`, `tarwin-stage0`); several of those also have a
hosted conformer. The search matches declarations by text, so a conformance
spread over more than four lines before its brace would be missed. Driver
packages, `tvmm`, `libtessera` and `tarboot` are left out.

| Package | In a kernel or package source | On-target evidence only | Hosted kernel only | Host tests and tools only, or none |
| --- | --- | --- | --- | --- |
| `kcore` | 4 (1 in the linked kernel) | — | `KernelRwLockBackend` | `IntrusiveDoublyNode`, `IntrusiveHashNode`, `IntrusiveHeapNode`, `IntrusiveNode`, `IntrusiveTreeNode`, `KernelSleepLockBackend` |
| `tarwin-arch-aarch64` | — | `ArmWatchdogIO` | — | — |
| `tarwin-arch-x64` | 1 | — | — | — |
| `tarwin-boot` | 4 | `TPMFIFORegisters` | — | — |
| `tarwin-device` | 16 | `InterruptCallContext`, `InterruptsCallContext`, `IoPorts`, `Smmuv3Memory`, `Smmuv3Registers`, `VirtBootFenceBus` | — | `AcpiHost`, `AmdViMemory`, `AmdViRegisters`, `ColdVirtReadRegisters`, `ColdVirtRegisters`, `DeviceCallMachine`, `DevicePowerHardware`, `DeviceResetHardware`, `DmaPoolBackend`, `DoorbellCallContext`, `DoorbellVmLifetime`, `DriverContextBackend`, `DriverLog`, `DriverRestartPlatform`, `FirmwareCallContext`, `InterruptVectorBackend`, `MsiConfigPlatform`, `MsiXTablePlatform`, `PciEnumerationAccess`, `PowerControl`, `RiscvIommuMemory`, `RiscvIommuRegisters`, `VirtBootFenceReadBus`, `VtdRegisters`, `VtdTableMemory` |
| `tarwin-gpu` | 3 | — | — | `FenceCallMachine`, `GpuRecoveryEvidence` |
| `tarwin-hv` | — | — | — | `RegisterCallContext`, `VMXProcessor`, `VirtualMachineCallContext` |
| `tarwin-image` | 1 (1 in the linked kernel) | — | — | — |
| `tarwin-ipc` | 17 | `PortCallMachine`, `PortWaitUserOutput`, `SignalCaller`, `SignalPorts` | `TimerCaller` | `ChannelCallCaller`, `PortRingAsyncCallBackend`, `RingChannelCallLookup`, `RingChannelCallWake`, `RingChannelEvents`, `RingChannelLookup`, `RingChannelResponseLookup`, `RingChannelResponsePorts`, `RingChannelResponseTarget`, `RingPollMachine`, `RingSubmissionMemory`, `ServiceCallMachine` |
| `tarwin-loader` | 1 | — | — | `CPUFeatureByteProvider`, `ConfirmedW0Store`, `ImageInstanceMemory` |
| `tarwin-mm` | 2 | `MemoryPressureMachine` | `MemoryCallContext` | `ReclamationWaitMachine` |
| `tarwin-net` | — | — | `EndpointCallContext` | `StreamShutdownContext` |
| `tarwin-panic` | 4 | `WatchdogRegisterIO` | — | `DiagnosticSink`, `DiagnosticSource`, `EraseDevice` |
| `tarwin-power` | 1 | — | — | `DeviceManagerLink`, `PowerCallHost`, `PowerCallUserMemory` |
| `tarwin-sched` | 2 | `SchedulerTargetClock` | `SchedulerFrequencyHardware` | `PreemptionAccounting`, `SchedulerCPUAccountingBinding`, `SchedulerCounterSource` |
| `tarwin-security` | 4 | `ProtectedPortCPUs` | — | `KernelRandomCallContext`, `ProtectedPortProcessor` |
| `tarwin-syscall` | 23 | `CallMachine`, `ChannelUserInput`, `ChannelUserOutput`, `LogCallContext`, `NamespaceContext`, `PinnedWaitWord`, `SystemInfoContext`, `TimeCallClock` | `ObjectWaitContext`, `ProcessLaunchContext`, `ThreadSpawnContext`, `WaitQueueContext` | `ChannelCallContext`, `CrashReporterContext`, `DebugCallContext`, `DonationScheduler`, `EndpointIoContext`, `FileIoContext`, `MemoryObjectContext`, `ObjectWaitAsyncContext`, `PresenceContext`, `ProcessLaunchMachine`, `RandomCallContext`, `StreamContext`, `ThreadControlMachine`, `TimeDetailsSource`, `TraceCallContext` |
| `tarwin-trace` | 5 (1 in the linked kernel) | — | — | `CrashSnapshot`, `ErstPlatform`, `KernelObserverPlatform` |
| `tarwin-update` | 6 | `EnrolledSigningRoots`, `SoftRebootPlatform` | — | `EspMedia`, `LiveActivationPlatform`, `RequiredDriverInventory`, `SectorMedia` |
| `trfs` | 7 | — | — | `ReadOnlyShares`, `TrfsBlockLink`, `TrfsSnapshotFrames`, `VolumeMedia` |

What follows from it, by section: §10 (the call providers, as listed
there), §16 (`Service*Context`, the ring-channel lookups and
`RingPollMachine`, `RingPollingPolicy`), §18.2 and §19 (every slot call
context, the IOMMU register blocks, `DriverRestartPlatform`), §23
(`VirtualMachineCallContext`, `RegisterCallContext`), §25
(`KernelRandomCallContext`), §26 (`PowerCallHost`, `PowerCallUserMemory`),
§27 and §28 (`KernelObserverPlatform`, `CrashSnapshot`), §29
(`BootSetStore`, `LiveActivationPlatform`, `SoftRebootPlatform`,
`TrainAuthority`, `RequiredDriverInventory`), §30 (`PanicPlatform`,
`WatchdogRegisterIO`, on a probe only) and §12 (`SchedulerMachine`, on the
conformance guest only; `SchedulerCPUAccountingBinding` and
`SchedulerCounterSource` in tests only).

The table at 3717. The script collects 226 public protocols (the kernel
packages have gained modules under `kernel/`, `providers/`, `recovery/`
and `random/`, which are read as package sources; modules whose name
has `Hosted`, executables, benchmarks, fixtures and profiles are not).
101 have a conformer in a package source or the linked kernel, 26 on a
target only, 9 in a hosted kernel only and 90 in host tests and tools
or nowhere. Three have a conformer in `tessera/build/tarwin-kernel`
itself: `ByteSource`, `KernelTableEncoding` and `PanicSnapshots`; the
linked kernel reaches the other packages through functions and
`@_extern` symbols, not through these protocols. A conformer in a
package source is not a kernel that runs it: the call contexts that
moved to the first column since 2449 are conformed to by the
kernel-profile modules (`TarwinCallKernel`, `TarwinIPCKernel`,
`TarwinDeviceKernel`), which `build-kernel.sh` does not list
(Overall 4). Named at 2449 outside the first
column and in it now (46): `ConfigSpaceBackend`, `DeviceKitFamilyType`, `DmaCallPlatform`, `DmaCreateContext`, `Driver`, `InterruptSourceBackend`, `MmioCallContext`, `SlotConfigContext`, `SlotDomainCallContext`, `SlotPowerContext`, `SlotResetContext`, `FenceScheduler`, `PortNamespace`, `PortNotifications`, `PortWaitScheduler`, `PortEnterCaller`, `PortRingBackend`, `PortRingCallBackend`, `PortRingChannelBackend`, `RingPollingPolicy`, `ServiceReceiveContext`, `ServiceReplyContext`, `PanicPlatform`, `SchedulerMachine`, `ChannelNamespace`, `CurrentProcessContext`, `EventNamespace`, `ExitingProcessContext`, `HandleCallContext`, `HandleRetirement`, `UserCopyPrimitive`, `ChannelCreateContext`, `CurrentThreadContext`, `JobControlContext`, `ObjectPropertyContext`, `ProcessControlContext`, `ThreadControlContext`, `ThreadExitContext`, `ThreadManagementContext`, `ThreadObjectContext`, `ObjectWaitParkContext`, `ThreadCreationContext`, `WaitCallContext`, `PanicSnapshots`, `BootSetStore`, `TrainAuthority`. Named at 2449 and no longer a public
protocol of a kernel package source (0): . The paragraph above was
written at 2449 and is kept; where it and the table differ, the table
is the later reading.

## Corrections made to the specification

| Date (main sequence) | Section | Correction |
| --- | --- | --- |
| 2173 | §4.3 rule 3 | Verified boot is section 6.4, not 25.6 |
| 2173 | §6.2 step 2, §7.2 step 1, §25.3 table | Trust stores are section 25.3; standard installations are section 25.5 |
| 2173 | §10.4 | Rings are section 19.5 and doorbells section 22.3, not 19.6 |
| 2422 | §36.1, Appendix B | Packages beyond the table take the lowest layer their dependencies allow and are recorded in `docs/decisions.md` (TW-024); the table had no rule for `tarwin-panic`, `tarwin-update`, `tarwin-image`, `tarwin-task`, `tarwin-arch-hosted` |
| 2443 | §25.4, Appendix B | `tessera.scheduling.realtime` and LibTessera's `tessera.thread.realtime` are one entitlement; either name grants the `Deadline` class (TW-025) |
| 2443 | §13.4 rule 1, Appendix B | Write and Execute together fail with `NotEntitled` for every process; LibTessera's `tessera.jit` is granted to no image (TW-026) |
| 2443 | §18.5, Appendix B | A process ended by an uncorrectable memory error reports `Crashed`; `MemoryError` is the cause in its crash report, not a termination reason LibTessera does not define (TW-027) |
| 2443 | §30.1, §35, Appendix B | A kernel stack-protector failure panics with `TARWIN-P0003` (TW-028); neither section named its code |
| 2461 | §21.3 rule 1, §25.4, Appendix B | `tessera.network.raw` (raw and ICMP endpoints, system images only) added to the endpoint rule and to the list of kernel-enforced entitlements (TW-029); LibTessera named it and `tarwin-net` enforced it (EX-114), but the "complete list" did not have it |
| 2462 | Appendix A.2, Appendix B | Image region `2^32` to `2^43`, heap spans, stacks and mappings `2^43` to `2^46` (TW-030); the region to `2^40` could not hold the 28 bits of image entropy of §13.9 at either page size |
| 2465 | §31, Appendix B | The row "GPU and fences" no longer names a `GpuDevice` object; it states that LibTessera has no GPU or fence type and that Tarwin's part is section 22 (TW-031) |
| 2524 | §13.3, §25.4, Appendix B | `tessera.driver` added to the list of kernel-enforced entitlements: `Contiguous` memory objects and cache policy, images of profile `system` or `driver` only (TW-032); LibTessera required it for both operations and `tarwin-mm` enforced it (MM-068), but the "complete list" did not have it |
| 2550 | Appendix A.4, Appendix B | Ring indices are free-running 32-bit counters that wrap modulo 2^32; a ring has no limit on the entries it carries (TW-033). "Indices increase without wrapping" did not say what a `u32` index does after 2^32 entries, and `tarwin-ipc` had read it as the end of the ring (IP-044) |
| 2561 | §13.9, Appendix B | The kernel draws the position of a mapping or reservation made with `hint` 0 and without `Fixed`, in the region of Appendix A.2 with the entropy of stacks and heap regions; a nonzero `hint` is the lowest address the caller accepts (TW-034). Neither §13.9 nor Appendix A.2 said who draws; `tarwin-mm` had left it to the caller (MM-002, MM-057) and LibTessera to the kernel (LT-019 then, now LT-022), so the call failed |
| 2594 | §6.3, §29.1, Appendix B | A boot set is valid only in the slot its boot configuration names, and `tarboot` refuses it in any other; a train is published with a boot set for each of the slots A and B and the update service installs the one for the inactive slot (TW-035). §6.3 put the slot in the signed configuration and §6.5 selected a slot, but nothing said how they compose, and §29.1 spoke of one boot set installed into whichever slot is inactive; `tarboot` (BO-019) and `tarwin-update` (UP-028) had each recorded the missing rule |
| 2173 | §8.1, §8.2, §8.4, §14.1, §14.2 | Replaced terms of the superseded TIR kernel profile (`no_fp_regs`, `nounwind`, `percpu` attribute, `std`, `heap.alloc.*`, `typeid`) with their Embedded Swift meaning (TW-023) |
| 2707 | §19.3, Appendix B | MMIO mappings are shared with another process as doorbell grants and as CPU-visible device-local memory (TW-036); §19.3 named doorbells as the only exception while §22.1 rule 1 has the driver map its memory aperture into clients |
| 2707 | §22.1 rule 2, Appendix B; DeviceKit.md §18.2 | The client's `Process` handle a GPU or accelerator driver receives carries neither `Manage` nor `Inspect`, and the kernel requires neither (TW-037); DeviceKit.md §18.2 listed the handles a driver receives without the `Process` handle that §22.1 and §22.3 take |
| 2733 | TRFS.md, "Reserved extents" (record and index tag 5) | Added with the swap file by its implementer (ST-055), not by this audit. Read at 2735 against §13.7 and §20: a regular file may reserve one run of sectors that is in no snapshot's contents and is rewritten in place, which TRFS.md's rule of never overwriting objects "in a committed snapshot" still allows, and whoever writes an extent must encrypt and authenticate it under a key that does not outlive the boot, which is §13.7's per-boot key. No contradiction found; nothing changed |
| 2839 | §17.2 rule 2, §25.4, Appendix B | `tessera.power.wake` (a timer armed as a wake source, `Power.scheduleWake`) and `tessera.power.wakelock` (a `Cpu` or `Network` `WakeLock`) added to the list of kernel-enforced entitlements (TW-038); 16-libtessera.md sections 8 and 18 name both and `tarwin-ipc` and `tarwin-power` check them (PW-033, PW-035), but the "complete list" had neither |
| 2904 | §15.2, Appendix B | `Sync.requeue` named with the other wait-on-address calls, and the inheritance rule for a waiter it moves: it stops donating to the owner of the word it left, and a 32-bit waiter donates to the owner the target word names, read once at the move (TW-039). 16-libtessera.md section 7.4 defines the call and `tarwin-sync` implements exactly this (`AddressQueue.swift`, `requeue`), but §15.2 named three calls and no rule |
| 3717 | §20.4, §20.5, Appendix B | `Watch` named with `Node` and `File` as a kernel object over TRFS and over file-system servers, with its rule: made from a `Node` handle under that handle's rights, reporting changes to that node or, where the handle allows traversal, its subtree, and nothing outside it (TW-040). §31 sent the Namespace row's `Watch` objects to §20.4, 16-libtessera.md section 13 defines `Node.watch` and `Watch.read` and Appendix A.5 has a `watch` operation, but neither section named the object; `TRFSKernel` implements it this way (ST-059) |
| 4484 | §19.5, §20.1, Appendix B | A block device has one ring pair per hardware queue, and §19.5 refers to §20.1 for the block layer's rings (TW-041). §20.1 said "block rings, one per hardware queue" while §19.5 has "one ring pair per hardware queue", §21.4 says the same of network rings and Appendix A.4 defines a pair as a request ring and a completion ring; §19.5 cited §20.2, which names no ring. The implementation agrees with the corrected text: a block channel holds a request and a completion endpoint (`trfs/Sources/TRFSBlock/BlockChannel.swift:10`, `:11`) |
| 4581 | §10.4, §31, Appendix B | §10.4 gained the row "Random": the virtual-machine generation on a read-only kernel page mapped into every process, read before each draw; the Random row of §31 refers to it (TW-042). §31 had the kernel "report" a generation change and no section said how; `tarwin-security` (`TarwinRandomCore/Epoch.swift`) and LibTessera's random backend already compare a shared observation before every draw |
| 4842 | §29.1, Appendix B | §29.1 gained a paragraph: a delta extends one base snapshot; the update service asks for a train by the root of the snapshot its inactive slot holds, takes the whole system image when no delta from it is published, and refuses a delta with another base before downloading it (TW-043). §29.1 said the delta is applied "to a TRFS snapshot in the inactive slot" and no clause said which snapshot a delta is from; after an update by reboot the inactive slot holds the train before the running one, after §29.2 activations the newest one. `tarwin-update` refuses such a delta only after downloading it and has no whole image on the update path (section 29, the re-read of 4842). |
| 4943 | §30.1, §30.2 rule 3, Appendix B | §30.1 now has "the loss of `tessera.init` or of a system-critical process that is not restarted (section 30.2 rule 3)", and rule 3 says which processes the system-critical services are (the band of section 13.10), names `TARWIN-P0005` and has the loss of `tessera.init` itself panic at once (TW-044). §30.1 listed "the loss of a system-critical process" as a cause of a panic while rule 3 has `tessera.init` restart such services and panic only for one that "cannot be restarted"; read literally the first left nothing to restart. `tarwin-panic` already reads it this way (PN-020, `CriticalServices.swift`). |
| 5046 | §18.2 rule 1, Appendix B | Rule 1 now has the handler assert `SIGNALED` on the `Interrupt` object, names `Object.waitAsync` on the `Interrupt` handle as the binding to a port (the completion is the `Signal` completion of §9.6, and `Object.wait` is woken the same way), and has `Interrupt.complete` clear the signal and unmask (TW-045). The rule said "posts a completion to the port the driver bound it to" and no section or system call binds an interrupt to a port; main held two readings, a port fixed in the kernel with a packet kind of its own (`PortInterrupt`, used by the conformance guest and the virtio qtest tool) and the object's signal (the native device space, DV-099). The correction takes the second, which needs no call beyond §9.6 |
| 5363 | §5.1 | The exception to "features count as present only if every core has them" is section 12.6 (rule 3, cores that differ in optional features), not 12.8 (load balancing) |
| 5516 | §6.2 rule 2, §6.5 rule 1, Appendix B | What the protected firmware variable holds is "the slot state"; "boot configuration" names only the signed member of a boot set, which PCR 9 measures (TW-046). §6.5 rule 1 called the variable "the boot configuration" too and §6.2 rule 2 had `tarboot` read "the boot configuration" before selecting the slot whose boot set holds one; read as one object, PCR 9 would measure a tries counter |
| 5516 | §6.6 | The paragraph on the boot information block agrees with Appendix A.1: "the UEFI system table (through which the kernel reaches the runtime services)" for "the UEFI runtime services table" (offset 48 is the system table's address), all five security bits of offset 176 where it listed three, and the physical base, the command options and the panic record address of offsets 192, 200 and 208, which it did not name |
| 5653 | §7.1 rule 4, Appendix B | The rule names `.tirload` with the sections of TVISA.md §18.2 (TW-047). §18.2 does not list it and §7.3 puts the loader records in it, so an image could follow one or the other; `tarwin-loader` and `tarboot` accept it by name (LD-046) |
| 6045 | §22.3, Appendix B | A doorbell mapping is also never executable, and the kernel refuses the grant where it cannot make the client's mapping refuse loads and fetches, by the client's own translation or by a device model beneath the kernel that receives every access to the page (TW-048). §22.3 required a write-only mapping and was silent about a processor with no store-only user page; Ember.md §29.4 already had such platforms refuse the grant, and `tarwin-gpu` decides it so (`DoorbellEnforcement`, GP-044) |
| 7358 | DeviceKit.md Appendix A.2, Appendix B | A form other than `present` matches an array-valued property when the whole value or any one of the array's own elements satisfies it; specificity counts the dictionary's keys (DK-D14). A.2 defined the forms over one value while section 5.2 allows arrays and `dt.compatible` and `acpi.cid` are lists; `tarwin-device` had chosen this reading (DV-109, `MatchForm.matches`) after comparing the whole property made a dictionary naming one `compatible` string match no node that carries two |
| 7798 | §7.5, §7.6, §29.3 steps 2 and 3, Appendix B | At a soft reboot the running kernel verifies the boot set and its kernel image as `tarboot` does at a boot, applies the image's relative relocations and chooses its virtual base and physical placement from fresh entropy (TW-049). §7.5 and §7.6 gave relocation and randomization to `tarboot` alone and §29.3, which has no `tarboot`, said "verifies it" of the boot set and named no one who admits, relocates or places the kernel image; `tarwin-update` implements the rule (UP-047, `admitSoftRebootKernel`, `placeSoftRebootKernel`), though no soft reboot that runs calls it yet (section 29) |

## Open questions about the specification

1. §1.2 names `TIR.md`, `TVISA.md`, `LibTessera.md` and `MosaicDisplay.md`,
   which are not in `tessera/roadmap/`; the LibTessera interface there is a
   PDF and `16-libtessera.md`.
2. §36.1 put §29, §30 and the kernel image's link in no package. Resolved
   at 2422 by TW-024 (see Corrections); the layering gap of `tarwin-mm` is
   in §36.
3. §29.3 step 4 measures "from step 3 to the system services running
   again", but Appendix A.1 has no field that carries the start instant
   across the jump; `tarwin-update` passes it to the trampoline entry
   (UP-014). The block may need a field for it.
4. Resolved at 2443 by TW-028: a kernel stack-protector failure is
   `TARWIN-P0003`, which is what
   `tarwin-security/stack-protector/StackProtectorRuntime.swift:12` and
   `tarwin-panic/Sources/TarwinPanic/PanicCause.swift:10` already do.
5. Resolved at 2443. §9.5, §12.3 rule 3 and §25.4 named
   `tessera.scheduling.realtime` and `tessera.tir.dynamic` where
   `tessera/roadmap/16-libtessera.md` names `tessera.thread.realtime` and
   `tessera.jit`. TW-025 makes the two real-time names one entitlement
   (implementation gap in §25); TW-026 states that `tessera.jit` is granted
   to no image, which is what `tarwin-mm` already does (§13).
6. Resolved at 2443 by TW-027 (see §18.5): the termination reason is
   `Crashed` and the crash report carries `MemoryError`.
7. Resolved at 2524 by TW-032. `tessera.driver` (MM-068, kernel
   entitlement bit 8) gates `Memory.create(Contiguous)` and
   `Memory.setCachePolicy`; 16-libtessera.md requires it for both and lists
   it as "system only", and §25.4 had no row for it. The row is added, for
   images of profile `system` or `driver`, and SE-055 implements it (§25).
8. x64 I/O ports. §19.2 lists what a `DeviceSlot` gives (MMIO ranges,
   interrupts, IOMMU domain, configuration access, power, reset, firmware
   calls) and DeviceKit.md's driver interface has the same resources; none
   is an I/O port range. Devices that decode only ports on x64 (the 8042
   of `drivers/ps2`, legacy serial ports, the CMOS clock, PCI I/O BARs)
   therefore have no specified access path, while §23.3 already names
   port I/O as a guest exit. Open: whether a slot grants port ranges that
   the kernel enforces through the task's I/O permission bitmap, or the
   kernel performs each access by a call, or such devices are served by a
   kernel-side shim. Not changed in the specification: each choice adds a
   kernel object or call that LibTessera's object-type list (16-libtessera.md
   section 3.2) would have to carry.
9. Calls for the `Power` resource. §9.4 says the resource grants "system
   sleep, reboot, shutdown, CPU and device power policy" and §10.5 rule 2
   puts dedicated polling CPUs under its policy, but §10 and
   16-libtessera.md section 23 number only `Power.read`,
   `Power.scheduleWake`, `WakeLock.acquire` and `DeviceSlot.setPowerState`
   (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift`). The power
   service therefore has no specified way to ask for a sleep, a restart, a
   polling CPU or a frequency ceiling. The kernel side exists behind
   `PowerAuthority` (`tarwin-power/Sources/TarwinPowerPolicy`, PW-043).
   Open: whether these are new calls on the resource handle (numbers and
   LibTessera names to assign) or operations of an existing call. Not
   changed in the specification: the numbering is LibTessera's contract.
   Extended at 2719 (§26 above): the same is true of what §26 has the
   power service receive or give. No call lets it read who holds which
   wake lock (§26.2), register or arm a wake source or a network wake
   pattern (§26.2, DeviceKit.md section 16.4), give the kernel a thermal
   zone and its samples from a `Thermal` driver (§26.4 rule 1,
   DeviceKit.md section 14.2), read the band the kernel's policy is in
   so that it can publish it (§26.4 rule 2), or read the energy accounts
   (§26.5). Each has its kernel side in `tarwin-power` and no number.
10. Job policy that no call can set. §11.1 lists eight policies of a job.
   The `JobPolicy` of 16-libtessera.md (64 bytes: `maxProcesses`,
   `maxThreads`, `maxHandlesPerProcess`, `memoryLimit`, `cpuShare`,
   `maxQos`, three deny flags) carries four of them. It has no jetsam
   band, I/O ceiling, entitlement ceiling or kill on close, and no other
   numbered call sets them, so the app lifecycle has no specified way to
   move an app between the bands of §13.10 (foreground, visible,
   background, suspended, cached). The two also differ on CPU: §11.1 says
   "Maximum share of CPU time over a window", LibTessera says `cpuShare` is
   a "relative weight" and has no window. `tarwin-object` follows
   LibTessera (`JobLimits.cpuShare`); the hosted kernel's contract type
   follows §11.1 (`tarwin-task/Sources/TarwinTaskCore/JobContract.swift:10`,
   a limit in parts per billion over `cpuWindowNS`, with a jetsam band and
   an I/O ceiling). Open: whether the missing rows go into the reserved
   words of `JobPolicy` or are set by the Launcher at `Process.launch`, and
   whether the CPU policy is a cap or a weight. Not changed in the
   specification: both answers change LibTessera's wire contract.
11. Resolved (TW-034): the kernel draws the 30 bits of §13.9 for a
   `Memory.map` without `Fixed` or a `Memory.reserve` whose `hint` is 0;
   a nonzero `hint` is the lowest address the caller accepts. `tarwin-mm`
   follows it (MM-191); what is left is each composition supplying the
   generator (§13 above).
12. Who turns on rv64 supervisor landing pads and shadow stacks. §5.1
   requires "Zicfiss and Zicfilp in supervisor mode" and SBI 2.0; §6.7 says
   each CPU enables them "before it runs any other kernel code"; §6.6
   gives the rv64 entry state without them. Both are switched by
   machine-mode state (`menvcfg.LPE` and `menvcfg.SSE`), which a
   supervisor cannot write, and SBI 2.0 has no call that asks for them
   (the firmware-features extension that does is SBI 3.0). So the kernel
   cannot do what §6.7 says on the required baseline, and a hart started
   through SBI HSM gets whatever the firmware chose. IM-016 has the
   handoff enable them, which only the QEMU staging prologue does (§13
   above). Since 2572 the tree holds the other answer too: the security
   execution probe asks for both through the SBI firmware-features
   extension
   (`tarwin-security/tests/SecurityExecutionProbe/Boot-rv64.S:31`, `:76`)
   and brings machine-mode firmware of its own to answer
   (`Firmware-rv64.S`), because the firmware QEMU carries "may predate
   that extension". The kernel entry itself now does both (AR-057): it
   accepts a hart firmware already configured and otherwise asks through
   that extension where firmware has it, and the port can observe the
   result (`rv64SupervisorControlFlowIntegrity()`); the specification
   requires neither of firmware yet. Open: whether §5.1 requires SBI 3.0 with the firmware-features
   extension (the kernel asks, per hart, and refuses to boot when
   refused), or §6.6 adds "supervisor landing pads and shadow stacks
   enabled" to the rv64 entry state and to every hart `tarboot` or the
   firmware starts. Not changed in the specification: the first changes
   the hardware baseline (TW-011), the second the boot contract of every
   rv64 platform.
13. Where assembly may live. §1.4 rule 2 confines assembly to "entry,
   exception and context-switch code, isolated in the `tarwin-arch-*`
   packages". Tarboot is specified by this document (§5) and has its own
   package (§36.1), so its entry code cannot be in a `tarwin-arch-*`
   package; the soft-reboot trampoline (§29.3) and the AES instruction
   sequences (§20.3) are in `tarwin-update` and `trfs` (see §1). Open:
   whether rule 2 names Tarboot's entry code and lets instruction
   sequences Swift cannot express stand beside their one caller, or
   whether the trampoline and the cipher rounds move into the
   `tarwin-arch-*` packages. Not changed in the specification: the rule
   as written is the stricter one, and widening it is a choice about the
   kernel's audit surface.

14. Calls for the `DeviceRoot` resource. §9.4 says the resource lets the
   DeviceKit manager "enumerate hardware, create `DeviceSlot`s and grant
   them to drivers", and §19.1 has the manager read the registry and its
   changes, but the system call table of §10 has no call that takes a
   `DeviceRoot` handle: the extensions bank holds only `DeviceSlot.*`,
   `MmioRange.*`, `DmaBuffer.create`, `Interrupt.complete` and
   `Fence.*`. The kernel side exists as context operations
   (`KernelDeviceContext.createSlot`, DV-096;
   `HardwareRegistry.change(deviceRoot:after:)`), with no number to
   dispatch them from. Open: the calls' names, bank and register shapes.
   Not changed in the specification here: call numbers are generated
   from the table and shared with LibTessera and the conformance
   definitions, so adding them is one change across those packages.

15. Which resource attaches a packet filter. §9.4 gives `Probe` the
   authority "Attach probes", held by "Trace service and developer
   tools", and gives `Network`, held by the network service, "packet-filter
   attachment". §27.4 rule 2 says "Attaching a probe requires the `Probe`
   resource (held by the trace service and the network service)", and
   §27.3 makes the packet filter and the endpoint filter probes. §9.4 also
   says `tessera.init` "passes each to the one service that needs it". So
   the three clauses disagree on who holds `Probe` and on whether a packet
   filter is attached with `Probe`, with `Network`, or with both.
   `tarwin-probe` accepts the `Probe` resource alone for every hook
   (`ObjectAuthority.swift:44`); no source checks `Network` for a filter
   attachment. Not changed in the specification: the answer decides
   whether the network service can attach tracing probes and whether the
   trace service can drop packets, which is a choice about authority.
16. Where a sender gives a packet's transmit time. §21.5 says pacing
   uses departure times "which QUIC in user space uses through a
   per-packet transmit time". The interface §21.2 refers to has no field
   for it: the `Datagram` record of `Endpoint.sendMany` is 56 bytes
   (buffers, count, flags, address, transferred;
   `tessera/roadmap/16-libtessera.md:1623`), `Endpoint.sendTo` takes
   buffers, an address and flags (`:1612`), and no endpoint option names
   a transmit time. `tarwin-net` takes it without changing any record
   (decision NET-047): send flag bit 2, with the time as the first,
   eight-byte buffer of the message; `libtessera` names both (LT-024).
   Not changed in the specification:
   naming that bit in `SendFlags`, or choosing another carrier (a wider
   `Datagram` record or a control buffer), belongs to the LibTessera
   interface, which section 31 only refers to.

17. Calls for GPU memory and fences. §22.1 rule 1 has the driver
   describe device-local memory "as physical memory objects over the
   device's memory aperture" and map them into clients, rule 2 has it
   attribute each allocation to a client, and §22.2 gives a fence a value
   "in memory visible to CPUs and devices"; but the extensions bank holds
   only `Fence.wait`, `Fence.signal` and `MmioRange.grantDoorbell` for
   this section. No call creates a `Fence` (nor says where its word lives
   and how a device and a client come to see it), makes a memory object
   over part of an aperture, maps one into a client, or charges an
   allocation. The kernel side exists as operations with no number
   (`KernelFences.create`, `DeviceMemoryTable.register` and `mapCpu`,
   `GpuFootprint.charge`, and for the native call context
   `KernelGpuMemoryContext.describeMemory`, `mapMemory`, `unmapMemory`
   and `releaseMemory`, GP-054). After TW-037 the specification excludes
   `Manage` and `Inspect` on the client's `Process` handle and names no
   other right; the kernel asks none (GP-050).
   Not changed here for the reason of question 14: call numbers are
   generated from one table shared with LibTessera and the conformance
   definitions.

18. `Default` work under thermal pressure. §26.4 rule 1 orders the
   policy over four classes: it "caps cluster frequencies, then restricts
   `Background` and `Utility` work, then caps `UserInitiated`, protecting
   `UserInteractive` and `Deadline` work". §12.1 has a sixth thread
   class, `Default`, between `UserInitiated` and `Utility`, which the
   rule neither restricts nor protects. `tarwin-power` reads the silence
   as "never restricted" (PW-001), so in the last step work the user is
   waiting for is capped while unclassified work on the same cluster is
   not, and a process escapes the cap on `UserInitiated` by not
   classifying its threads. Reading `Default` with `UserInitiated` (the
   last step caps every class below `UserInteractive`) or with `Utility`
   would both keep the order of §12.2. Not changed in the specification:
   which step takes `Default` is a choice of policy, and the text is not
   contradicted by another section.

19. A timer's slack when the caller states none. §17.2 rule 1 gives a
   timer "a slack the caller states or the thread's QoS implies: up to
   1 ms for `UserInteractive`, 5 ms for `Default`, 10% of the interval
   (at most 1 s) for `Background`". 16-libtessera.md section 8 gives
   `Timer.set` a `slack` argument of which "0 means precise", so every
   arming states a slack and none can leave it to the class; the kernel
   follows LibTessera and the class bands are unused (§17 above). The
   rule also names three of the six classes of §12.1; `tarwin-sched`
   reads `Deadline` as no slack, `UserInitiated` and `Utility` as
   `Default` (`TimerPolicy.swift`). Open: whether the class slack is a
   floor under a stated slack (then 0 is not precise for a `Background`
   thread), applies only to waits that take no slack argument (thread
   sleeps, wait deadlines), or needs a value of `slack` meaning "the
   class decides". Not changed in the specification: each reading
   changes what LibTessera's argument means.

20. Calls for the `Clock` resource. §9.4 has the resource "Set UTC time"
   for the time service and §17.1 has the service slew, step and (by
   the smear) announce leap seconds, but §10 and 16-libtessera.md number
   only `Time.read`, `Time.resolution` and `Time.realtimeDetails`
   (`tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift:123` to
   `:125`). The kernel side exists without a number
   (`PublishedClocks.update` with `.stepUTC`, `.slewUTC`, `.leap`). The
   same shape as questions 9 and 14, and not changed for their reason:
   the numbering is LibTessera's contract.

21. Families beyond those DeviceKit.md names. DeviceKit.md covers "every
   device a Tessera system can have, through families for every device
   class (sections 10 to 15)" and fixes families as protocols "with
   named system-service clients" (DK-D05). An ACPI laptop's battery,
   lid, thermal and hot-key methods read `EmbeddedControl` regions and
   are run from `_Qxx`, which needs a driver that owns the embedded
   controller and something that hands its bytes and events to whoever
   interprets AML. DeviceKit.md names neither that family nor which
   process interprets AML for the `Battery`, `Thermal` and `Sensors`
   drivers of sections 14.1, 14.2 and 13.3. `drivers/acpi-ec` defines
   an `EmbeddedController` family for it (PD-045). Open: whether
   DeviceKit.md gains the family (in 10.4, with the platform glue as
   its client) or the controller is to be reached another way. Not
   changed in DeviceKit.md: the choice fixes a protocol and its client,
   which the document reserves to itself.

22. The hypervisor domain of LibTessera. §33 rule 5 has "The hypervisor
   API is a LibTessera domain and follows LibTessera's versioning", and
   §23.3 lists eleven operations, but 16-libtessera.md defines no
   hypervisor domain and no numbers for it (the kernel's are
   train-private, decision HV-015). §23.3 also leaves open what a
   domain definition would have to fix: (a) how a monitor asks to see
   guest exceptions ("guest exception the VMM asked to see" has no
   operation that asks); (b) how a monitor chooses between the bitmap
   and "a dirty ring", and how a ring is drained; (c) which register
   sets exist and what each holds: the implementation chose integer,
   program and completion sets and, on x64, system, extended, local
   APIC and XSAVE sets (HV-021, HV-022, HV-028), and nothing yet for
   aarch64 EL1 system registers, rv64 VS-mode CSRs or their vector
   state; (d) how the state of the in-kernel interrupt controller,
   timers and paravirtual clock (§23.4) is read and written on aarch64
   and rv64, which §24.4's snapshots and live migration need; (e) whether the kernel bounds a
   machine's virtual CPUs by the host's processor count, as `admitVcpu`
   does, or only by §32's 512. Not changed in the specification: (a) to
   (d) are LibTessera's contract; (e) is recorded as a gap in section 23
   because §32 already states the limit.

23. Who verifies and measures a directly booted Tessera guest. §24.2
   has "Tessera guests boot directly with the Tarwin boot protocol
   (section 6.6) and a virtual TPM", so `tarboot` does not run in such
   a guest. §6.2 item 2 and §6.3 to §6.5 give `tarboot` the verification of the
   boot set's signature against the platform key chain, kernel address
   randomization (§7.6), the refusal of a boot
   set whose configuration names another slot, the extension of PCR 8
   and PCR 9 with their TCG events, the tries counter and the
   anti-rollback counter, and §6.6 has the TBIB carry the event log,
   the slot and the security state. Nothing says who does each of
   these on the direct path: tvmm before entry (then against which
   trust roots, and which of the slot, tries and rollback duties apply
   to a guest at all), or nobody (then what the guest's vTPM holds in
   PCR 8 and 9 and what security state its TBIB reports, which
   §25.6's attestation reads). `tvmm`'s Tessera guest path
   (`tvmm/Sources/TVMMLinux/TarwinGuest.swift`) verifies and measures
   nothing and has no vTPM (section 24, read at 3028). Not changed in
   the specification: the answer fixes a trust boundary between host
   and guest, which is a decision of the security model (§25.1), not a
   correction of wording.

24. Who the waiters left on a word lend to after a wake. §15.2 has
   "A 32-bit word that holds an owner thread identifier in its low bits
   with a waiters flag enables priority inheritance: the waiter's
   scheduling context is propagated to the owner." It does not say when
   the word is read. After the owner releases the lock and wakes one waiter, the
   word names a new owner (or none) while other waiters still sleep on
   it. If the owner is read once, when a wait is queued, those waiters
   keep lending to the thread that released the lock until each is
   woken, requeued or times out; if it is to follow the word, something
   must re-read it at every wake. `TarwinWaitDonation` does the first
   (EX-150; section 15, the entry of 3115, "Open"). Not changed in the
   specification: either answer is a rule of the donation protocol of
   §12.5, and the second costs a user-memory read per remaining waiter
   on the wake path, which is a design decision and not a correction of
   wording.
25. An object type and calls for keys and attestation. §25.7 has "Keys
   are kernel key objects that are never exported in clear" and
   "Cryptographic operations with key objects run in the kernel (or in
   the secure element when it holds the key), and their results, never
   the keys, are returned"; §25.6 has "Applications request attestation
   through LibTessera"; §9.4 gives the `Security` resource "Key
   management, attestation quotes, sealed storage". But §9.2's table of
   object types adds codes 19 to 32 and none is a key, LibTessera's
   types 0 to 16 have none, and LibTessera.md defines no call that
   creates, unlocks or uses a key, asks for an attestation statement or
   seals data, so §1.2's "Tarwin implements every LibTessera object and
   call natively" brings none either. As written, the security service holds a resource it can
   pass to no call, and a kernel key is an object no handle can name.
   This is the question of 9, 14 and 20 (a resource of §9.4 without
   calls) with an object type missing as well. The implementation has
   the keys and the statement as libraries with no caller (section 25,
   the re-read of 3633). Not changed in the specification: an object
   code, its rights and a set of calls are an interface to design with
   LibTessera.md, not a correction of wording.
26. Calls for work intervals, relative priority and the requested
   slice. §12.4 has "A `WorkInterval` groups the threads that produce
   something periodic, typically a frame. The owner declares each
   interval's start and deadline and marks its completion." and §9.3
   gives the object code 30; §12.2 rule 2 has "A thread's relative
   priority, −16 to +15, sets its weight; its requested slice (1 to 20
   ms, default 3 ms) sets its virtual deadline." Of LibTessera.md's
   thread calls, `Thread.setQos` and `Thread.setRealtime` are the two
   that set scheduling; it has no call
   that creates a work interval, adds a thread to one, begins or
   completes an interval, and none that sets a thread's relative
   priority or slice, and the list of Tarwin-only operations
   (`tarwin-syscall/extensions.txt`) has none either. As written, a
   work interval is an object no handle can name (as the key of
   question 25), and every thread runs at priority 0 with a 3 ms slice.
   The scheduler implements all three (section 12, the re-read of
   3778). Not changed in the specification: the calls, their rights
   and who may raise a priority are an interface to design with
   LibTessera.md, not a correction of wording.
27. How a thread, a process or a job gets an exception channel, and
   what an exception message and its answer are. §11.4 rule 1 has
   "delivered as exception messages to the thread's exception channel,
   then the process's, then each ancestor job's, then the system crash
   handler, until one resumes or terminates the thread", and §9.4 gives
   the `Debug` resource "Attach to processes, read their memory, receive
   their exceptions". Neither Tarwin.md nor LibTessera.md has a call
   that names a channel as the exception channel of a thread, a process
   or a job, a layout for the message beyond the four things rule 2
   lists, or the reply by which a handler resumes or terminates the
   thread. LibTessera.md section 20.2 has `Crash.setReporter`, which is
   one channel for a process, for a report made "before termination", so it
   can neither resume a thread nor stand for a thread or a job; its
   `Debug.attach` family names processes by identifier and has no
   Tarwin call numbers but `Debug.break` and `Debug.isAttached`. The
   list of Tarwin-only operations (`tarwin-syscall/extensions.txt`) has
   nothing for exceptions. As written, the first three steps of the
   chain cannot be reached and every fault goes to the crash handler.
   `tarwin-object` implements the order over handlers its caller
   supplies (section 11, the re-read of 4230). Not changed in the
   specification: the calls, the rights they ask, the message and the
   reply are an interface to design with LibTessera.md, not a
   correction of wording.
28. Where the per-thread message area of a synchronous call is, and
   how a Service comes to exist. §16.4 rule 3 has "Messages of up to
   128 bytes and 4 handles travel in registers and a per-thread message
   area, with no copy through kernel buffers", and rule 1 "A `Service`
   object is bound to the server end of a channel." Neither Tarwin.md
   nor LibTessera.md says whether the area is memory of the thread's
   process that the kernel maps or pins (and then how a thread names
   it, and how many message bytes the registers carry) or kernel
   memory; and no call creates a Service, binds one to a channel end or
   returns a handle to one, though §9.2 lists `Service` as an object
   type (28). `tarwin-ipc` chose kernel memory for the area (IP-068), which
   copies a direct message twice where the clause has no copy through
   kernel buffers, and binds a Service implicitly at the first
   `Service.receive` or blocking `Channel.call` on an end (IP-062), so
   the object is one no process holds (section 16, the re-read of
   4400). Not changed in the specification: the area's place and a
   Service's creation are an interface to design with LibTessera.md,
   and the 0.6 µs budget of rule 4 depends on the answer.

29. Calls for peer-to-peer DMA and for binding a PASID. §19.4 rule 4
   has peer-to-peer DMA map "one device's memory aperture into
   another's domain, only when both slots' drivers agree through
   DeviceKit", and rule 5 with §13.12 has the kernel bind "the
   process's page tables to the device's PASID". The only DMA call of
   §19.4 is `DmaBuffer.create(domain, memory, range, direction)`, whose
   source is a Memory object; no call takes a second slot or an
   `MmioRange` as the source of a mapping, none binds or unbinds a
   PASID for a process, and DeviceKit.md does not say how two drivers
   agree (its only statement is the row for ATS, PRI and PASID in its
   section 10.1: "Enabled when the device's family needs shared virtual
   addressing (Tarwin.md section 13.12)").
   The mechanisms exist without a call (`IoDomain.createPeer`,
   `SvaDomain`, `SharedVirtualAddressingTable`; section 19, the re-read
   of 4705). Open: the calls' names and arguments, which handle proves
   the other driver's agreement, and which handle names the process
   whose tables a PASID is bound to. Not changed in the specification:
   the agreement is an interface to design with DeviceKit.md and
   Ember.md section 8.1.

30. How a device names the snapshot it holds when it asks for a train.
   §29.1 as corrected at 4842 (TW-043) has the update service ask "for
   a train by the root of the snapshot the inactive slot holds" and take
   "the train's whole system image when no delta from that snapshot is
   published". The specification names no protocol for the download
   (section 29 of this ledger, the fold of 4484), so the form of the
   request is open: the root in the path, as a query, or a list the
   publisher serves of the bases it has deltas from. Also open: how
   many earlier trains a publisher keeps deltas from (the 52 trains of
   §33.4 bound the kernels a soft reboot accepts, and no clause bounds
   the bases). Not changed in the specification: both belong with the
   download protocol, which no roadmap document defines.
   At 5736 `tarwin-update` chose the path (UP-043: the delta from root
   R is under `FROM-<R in hexadecimal>/`, the whole image at the
   train's prefix, and a missing manifest means "no delta from R").
   The second half stands. UP-043 also made one exception §29.1 does
   not state: no whole image is taken onto the volume a system image
   was activated from without a reboot (section 29 of this ledger,
   the fold of 5751).
31. How `tessera.init` and the kernel agree that a system-critical
   service cannot be restarted. §30.2 rule 3 (as corrected at 4943,
   TW-044) has `tessera.init` restart the processes of the
   system-critical band and "a service that cannot be restarted panics
   the system". Watching needs no call: a `Process` handle signals its
   termination (§9.6). The panic does. Either `tessera.init` decides,
   and then it needs a call that panics the system, which §10 does not
   have; or the kernel decides, and then it has to know which new
   process replaces which lost one and by when, which no call tells
   it. `tarwin-panic` chose the second (PN-020: the supervisor
   registers each service and its replacement, the kernel panics on a
   missed 30 s deadline, on the supervisor's report of a failed
   restart, or on the fifth loss within 5 minutes), and its `register`
   and `restartFailed` have no call number, no LibTessera operation in
   16-libtessera.md and no resource or entitlement that would limit
   them to `tessera.init`. Not changed in the specification: a call is
   an addition to §10 and to LibTessera's surface, not a correction.
32. What becomes of the requests the kernel keeps when no replacement
   driver comes. §19.6 rule 2 keeps outstanding block requests and
   network queues and says "nothing returns an error to applications
   yet"; rule 3 covers the replacement and rule 5 the device that has
   gone. DeviceKit.md 8.5 rule 4 makes the node `Failed` after five
   failures in ten minutes: "its family endpoints report
   `DeviceUnavailable`, the manager tries the next matching driver".
   That speaks of family endpoints, which are DeviceKit's; of the
   requests the kernel's block and network paths kept, no rule says
   whether they wait for the next matching driver (and are resubmitted
   to it), or complete, with what status, when there is none.
   `tarwin-device` chose (DV-103, point 2, a row main has again at
   6370: see section 19) that the manager's kernel path calls `abandon`,
   which completes the kept requests with the data path's unavailable
   error and forgets the group, so a later driver starts with nothing
   to replay. Not changed in the specification: whether a different
   driver may receive the kept requests, the status they otherwise
   complete with, and the call by which DeviceKit tells the kernel it
   has given up are additions to §19.6 and DeviceKit.md 8.5, not
   corrections.
33. In what state a soft reboot that fails in step 3 hands over to the
   reboot through firmware. §29.3 step 3 lists "DeviceKit quiesces
   every device; the kernel stops every process, masks interrupts,
   parks secondary CPUs, and jumps", and the section ends "A full
   reboot through firmware happens when the train updates firmware or
   `tarboot`"; it names no failure of step 3 and so no recovery from
   one. `tarwin-update` chose (UP-041) that a failed quiesce resumes
   the devices it had stopped before the full reboot, and that a
   failure after a successful quiesce (a processor that will not
   park, a kernel that cannot be placed) goes to the full reboot with
   devices stopped, processes stopped and interrupts masked (section
   29). Not changed in the specification: whether such a failure must
   undo the earlier parts of step 3 so that the shutdown of section
   26.3 can run in order, or may reset the machine as it stands, is
   an addition to §29.3, not a correction. UP-044 (at 6370) adds the
   means, `resumeProcesses`, and leaves the call to whoever asked for
   the soft reboot; the specification still names no such caller.
   UP-048 (at 8240) makes the choice in the sequence: a failure after
   the stop undoes step 3 in reverse (processors, interrupts,
   processes, devices) and then asks for the reboot through firmware,
   and only when a process or a device stays stopped is the machine
   reset as it stands (`resetRequired`; section 29). The question
   stays open for the specification alone: whether §29.3 should
   require the undo, which is still an addition, not a correction.
34. Where the slot state is kept on a UEFI machine. §6.5 rule 1 has
   "The slot state in a protected firmware variable (or the SoC's
   equivalent)", and rule 3 keeps the anti-rollback counter "in the
   TPM's NV storage or the secure element". `tarboot` keeps the slot
   state in a TPM NV index on every machine, UEFI ones included
   (BO-012, BO-054; section 6), on the reading that the rule names no
   encoding. A UEFI variable and a TPM index are protected
   differently: an authenticated variable is written only with a
   signature under a key the platform enrolled, which `tessera.init`
   (rule 2, the success flag) and the update service (§29.1, arming a
   slot) would have to hold; the index of BO-012 is written by anyone
   who can reach the TPM and knows its authorization value, which on
   the raw payload is empty (`tarboot/soc/Boot.swift:230`). Not
   changed in the specification: whether rule 1 means a UEFI variable
   wherever there is UEFI, or any storage firmware and the kernel can
   write and nothing else can, and who besides `tarboot`, the kernel
   and `tessera.init` must be unable to write it, is a choice of
   threat model, not a correction.

35. Which sections an image may have beyond those of TVISA.md §18.2
   and `.tirload`. §7.1 rule 4 is a closed list. `tarwin-loader`
   accepts four more names (LD-046, LD-060, LD-098): `.note.tessera`,
   the section form of the `PT_NOTE` notes; `.dynsym` and `.dynstr`,
   a table of exported functions, in an image that rule 3 forbids
   `PT_DYNAMIC`; and `.tirinit`, which carries the
   initializers §7.2 step 5 runs. The last is the substantive one:
   step 5 needs each initializer's entry, type tag and priority, the
   eight tables of §7.3 hold none of them, and TVISA.md gives
   initializers as function indexes of the module, not a native
   encoding. Either §7.3 gains a ninth table or rule 4 gains a
   section; the loader chose the section and `tarboot`'s copy of the
   check does not know it. Not corrected here: which of the two is the
   format is a choice for the owners of TVISA.md and of the image
   linker, and the dispatch-field table of version 2 of `.tirload`
   (recorded in this section's entry at 2765) is a second table §7.3
   does not list.

36. How a user trace event reaches its ring without a system call.
   §28.2 has "user trace events written by LibTessera's `Trace` calls
   into per-thread rings without system calls". The specification
   names no way for a thread to get such a ring or the word that says
   a category is enabled: §10 has no call for it, Appendix A.2 names
   "Kernel time page and LibTessera shared pages" without saying a
   trace ring or an enable bitmap is among them, and §11.2 rule 1,
   which lists what the kernel sets up for a new process, names
   neither. The LibTessera specification
   (`16-libtessera.md` section 20.1) says something else again: "a
   shared-page bitmap check" when the category is disabled and "a
   per-process shared ring consumed by the system tracer". The
   implementation took a third way: six trace system calls in the call
   table (128 to 133), a provider for them, and a LibTessera that
   enters the kernel for every event and for the enabled check, while
   the per-thread ring of §28.2 exists as a format with a producer
   that only a conformance case constructs (section 28's entry at
   5719). Not corrected here: whether the ring is per thread or per
   process, who maps it and when, and whether the six calls stay as
   the path for a process that has no ring, are choices for the owners
   of LibTessera and of the trace service. Until one is made, the
   sentence of §28.2 has no conforming implementation and the calls
   have no text in Tarwin.md.
   Since LT-037 LibTessera has the user side: a writer for the
   per-thread ring of `tarwin-trace` and a category bitmap with a fixed
   rule from name to bit (`libtessera/Sources/LibTesseraNative/TraceRing.swift`).
   That settles the ring as per thread, the record and the bitmap rule.
   Still open: who maps the ring, its counts and the bitmap and how the
   thread learns their addresses, and the six calls remain for a thread
   without a ring.

37. What `tessera.network.local` allows. §21.3 rule 1 says
   "`tessera.network.local` for link-local and multicast discovery".
   LibTessera section 15 (`16-libtessera.md:1528`) says of the same
   entitlement "(loopback only)". `tarwin-net` follows Tarwin.md: a
   process holding only this entitlement may bind link-local and
   multicast addresses and is refused loopback (section 21's entry at
   5751). Tarwin.md is the kernel's normative text and reads as the
   intended meaning (discovery of devices on the local network), so it
   was left; the sentence to correct is LibTessera's, which this audit
   does not own. Until it is, an application written to LibTessera's
   sentence is refused the one thing that sentence promises.

38. The calls of the `Network` resource, of tunnel endpoints and of the
   choice of control law. §21.3 rule 2 has the network service install
   "per-application policy: which interfaces an application may use
   (for example, no cellular data), and filtering rules"; rule 3 has
   VPN applications "receive tunnel endpoints" and names "the
   application's tunnel ring"; §21.1 makes CUBIC "selectable". No
   roadmap document defines a call for any of the three: LibTessera
   section 15 lists endpoint calls for protocols 0 to 3 and an option
   list with no control law, and Tarwin.md's call table has no entry
   for policy, filtering rules or tunnels. `tarwin-net` has the
   functions and nothing can call them (section 21's entry at 5751).
   Not corrected here: which object the `Network` resource is
   exercised on, whether a tunnel endpoint is a fifth protocol of
   `Endpoint.create` or its own object with a ring, who selects the
   control law (the application per endpoint, or the network service
   per application or system-wide) are choices for the owners of
   LibTessera and of the network service. A second question sits
   beside them: §21.1 does not say what a UDP send larger than the
   path's MTU does (fragment or refuse); the implementation does a
   third thing (section 21's entry at 5751).

39. The job the kernel's own allocations are charged to. §14.5 says
   "Kernel memory is charged to the job on whose behalf it is
   allocated", and §14.1's entries take no job argument. Nothing says
   which job is charged when there is none on whose behalf: an
   allocation from an interrupt handler, from a kernel thread (the
   pressure thread of §13.10), or during boot
   before the root job exists. The implementation takes the job from
   the environment and fails the allocation when it is zero
   (`tarwin-mm/Sources/TarwinMM/KernelAllocator.swift:248`; section
   14's entry at 6174), and no row of `decisions.md` names a job for
   the kernel itself. Not corrected here: whether such memory is
   charged to the root job, to a kernel job outside every limit, or
   to the job of the interrupted thread changes what a job's memory
   limit (section 11; footprint, §13.13) means, and the choice is the memory manager
   owner's to record as a decision before the linked kernel starts a
   heap (IM-017).

End of the audit.
