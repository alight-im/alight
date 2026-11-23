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
2679.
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
     See §36.2.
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
  - **Gap, §5.1 rv64 ("AIA (Ssaia, IMSIC, APLIC)"):** the rv64 admission
    takes the `Ssaia` extension bit only (`RV64ProcessorAdmission.swift`,
    `aia`); the snapshot it decodes has no word for an IMSIC or APLIC, so
    a hart with the extension on a platform without the two controllers
    would pass. The kernel side is the same (`RvProcessorSetFeatures`).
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
  Gaps: no PE32+ application for rv64; UFS boot storage is not read on
  UEFI.
- §6.3: configuration parser `tarboot/Sources/Tarboot/BootConfiguration.swift`;
  member inventory (`tessera.init`, `devicekit.manager`, system image root
  hash) `tarboot/Sources/Tarboot/BootSetInventory.swift:165`.
- §6.4: PCR 8 and 9 `tarboot/Sources/Tarboot/ProtectedBootAdmission.swift:112`;
  PCR 10 `tarwin-boot/Sources/TarwinBoot/ProcessMeasurement.swift:34`; PCR 11
  and 12 indices `tarwin-boot/Sources/TarwinBoot/RootMeasurement.swift:4`;
  DICE `tarwin-boot/Sources/TarwinBoot/Dice.swift:25`.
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
  `FirmwareInput.swift:15`); leaving boot services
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
    `rv64` (BO-068). Gap: no rv64 application; the composed x64 and rv64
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
  No kernel composition conforms its address space to
  `ImageInstanceMemory` or calls these yet.
  (Read against the source at 3564 and stands: the five functions are at
  `ImageInstance.swift:82`, `:113`, `:154`, `:189` and `:206`, and the
  only sources naming `ImageInstanceMemory` are that file and its test;
  tests not run.)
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
  its non-sleeping paths on the three targets. Since EX-135 it also conforms to `ObjectPropertyContext` and `ThreadObjectContext`, with the info record of each type asked of `CallMachine.objectInfo`. Still a **Gap:** nothing in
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
  caller; and nothing programs FEAT_LPA2, so the 64 GiB half of the row,
  and the kernel range "2^52 with FEAT_LPA2" of §13.1
  (`AddressSpace.swift:39`, `kernelAddressWidth`), are values no
  translation code installs.
- §13.1 aarch64: the translation control fixes both halves at 48 bits
  (T0SZ and T1SZ 16, `EL2Control.swift:83`, AA-020), which is what "4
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
  of the image as a guarded page
  (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:52`);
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
  was freed. **Gap:** no kernel source calls it; outside tests nothing
  conforms to `ReclamationWaitMachine` or constructs a sleepable
  allocation context.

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
    `TarwinKernelAllocator` is constructed in one place, a test
    (`tarwin-mm/tests/TarwinMMTests/KernelAllocatorInterfaceTests.swift:63`).
    The two generic containers written against kcore's `KernelAllocator`
    (`kcore/Sources/KCore/Vector.swift`, `HashMap.swift`) are named by no
    source outside kcore. So the entries have no caller of either kind:
    not the compiler's lowering, not a kernel package.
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
  handles takes the channel path (IP-065).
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
  Still open: `FirmwareCallContext` and
  `DoorbellCallContext` have no kernel conformer; the hardware behind
  `DeviceCallMachine` (`configSpace`, `controlHardware`, `mapRegisters`,
  `teardown`, `isolate`, `dma`, `interrupts`) is supplied only by the package's tests; no linked kernel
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
  (`tests/I2CHIDTests`, against the `I2CHIDSimulation` model). The family is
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
  - **Gap, §20.3 ("Its pager supplies the pages of file memory
    objects"):** `TrfsFilePager` conforms to the memory manager's
    `FilePager` (`trfs/Sources/TRFS/FilePager.swift:43`) and is constructed
    only in tests (`trfs/tests/TRFSTests/FilePager.swift:51`,
    `tarwin-mm/hosted/Integration/Tests/HostedPagerIntegrationTests/FilePagerTests.swift:81`).
    No source makes a file memory object over a mounted volume.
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
- Gap: no kernel image registers `FenceCalls` over `KernelGpuFenceContext`
  in its dispatcher yet, and none implements `FenceCallMachine`: the QoS
  and `donate` half over `SchedulerHeart` and `pinFenceWord` over the
  Memory objects of `tarwin-mm` exist only in the host tests' machine.
  `createFence` has no call number (the private call bank has no fence
  creation call), so nothing in user mode reaches it.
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
  `gpu.doorbell-revocation` runs on the aarch64 machine
  (`conformance/guest/Sources/GuestCases/GpuDoorbell.swift`, GP-046): the
  image hosts a kernel at EL1 and a client at EL0 under a stage 2 that
  leaves the doorbell page unbacked, and hands each access to
  `TvGpuDoorbellPage`. The client's leaf is the one
  `armUserPageCached` makes, the grant goes through `DoorbellEnforcement`,
  `grantDoorbell` and `DoorbellMappings`, and the kernel's own exception
  registers show stores completing, loads and fetches faulting, and a
  translation fault with nothing reaching the device after
  `DoorbellMappings.revoke`. Gap: no x64 or rv64 case; the image boots
  there with nothing beneath it to trap the page.
- §22.3 attributes: `tarwin-gpu/Sources/TarwinGPU/Doorbell.swift`
  (`DoorbellEnforcement`, GP-044). No supported instruction set can make a
  native process's page store-only, so ordinary device memory is refused as
  a doorbell and only a page trapped by a device model that faults loads
  and fetches is granted; the paravirtual GPU's doorbell page is specified
  that way (`drivers/tvgpu/Sources/TvGpuGuest/Doorbell.swift`, GP-045).
  Gap: outside the conformance guest's aarch64 case no architecture port or
  VM hook consults the decision yet, and tvmm does not yet expose the
  paravirtual doorbell page to a guest.

- Re-read clause by clause at 2707. Who calls what: outside its own
  tests, `TarwinGPU` is imported by the conformance guest
  (`conformance/guest/Sources/GuestCases/Gpu.swift`, `GpuDoorbell.swift`)
  and by the hosted drivers (`drivers/metal-gpu`, `drivers/mac-display`).
  It is in the module list of the kernel image
  (`tessera/build/tarwin-kernel/build-kernel.sh:123`), but no source of
  `TarwinKernel` names a type of it, so `GpuFootprint`,
  `DeviceMemoryTable`, `GpuAddressReservations`, `PresentationQueue` and
  `KernelFences` run only in the guest cases and host tests.
- Gap, §22.1 rule 1 ("which the driver maps into client processes (for
  CPU access through resizable BARs) on Ember's request"):
  `DeviceMemoryTable.mapCpu`
  (`tarwin-gpu/Sources/TarwinGPU/DeviceMemory.swift:242`) validates the
  mapping and hands it to a platform callback; nothing implements the
  callback. No call registers a device-local object or maps one into a
  client: `MmioRange.map` maps for the caller only
  (`tarwin-device/Sources/TarwinDevice/MmioCalls.swift:157`), and
  `PhysicalMemoryUse` (`tarwin-mm/Sources/TarwinMM/MemoryObject.swift:20`)
  has `mmioRange` and `firmwareTable`, neither made from a part of an
  aperture. The specification names no call for it: open question 17.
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
  their caller and store the initial value before a handle exists; making
  the word visible to the device and mapping it read-only into clients is
  left to "the composition" (`FenceCalls.swift:309`), which no package
  has. "Fences can be exported to other processes": a handle derived with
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
    mechanism. `admitVcpu` (`Guest.swift:243` to `:249`) refuses a virtual
    CPU once the machine has as many as the host has processors
    (`count >= hostCount`). §23 and §32 ("Virtual CPUs per machine | 512")
    state no such bound; §24.2 puts "Up to the host's count" on tvmm's
    defaults, not on the kernel; no decision row records the choice, and
    the conformance tests assert it
    (`conformance/tests/HypervisorConformanceTests/Hypervisor.swift:108`
    to `:112`, `conformance/tests/LimitsConformanceTests/Boundaries.swift:127`
    to `:129`). A monitor that overcommits processors, which §23.8's
    density target presumes, is refused by the kernel.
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
  console and block models give a record, so a machine with any other
  device cannot be snapshotted; aarch64 and rv64 vCPUs give none (no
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
    virtio disks from slot 2 (at most 29), the PCIe bridge with its ECAM
    segment and memory window, the in-kernel local APIC and ACPI power
    control. "Nothing else exists" (`:16`).
  - **Gaps, §24.3.** The device models of every other row are
    constructed by no source outside their own files and the tests:
    `VirtioNet` (`NetworkPCI.swift`; `Run.swift:17` prints "the KVM
    backend has no network device yet" and runs the guest without one, so
    neither NAT nor a bridged attachment exists and `NetPolicy`,
    `Network.swift:3`, is read by nothing), `VirtioRNG`, `VirtioVsock`,
    `VirtioInput`, `VirtioSound`, `VirtioFS` with its DAX windows,
    `VirtioIOMMU`, `VirtioBalloon`, `VirtioGPU` (`GpuPCI.swift`, with
    `DisplayController`; no `tessera.tvgpu` device and no Venus context
    exist in the package at all), `VirtioPmem` and `VirtioRTC` (the
    "PTP clock" row). The Display row has no caller either:
    `MetalPresentation.swift` is named only by a check tool
    (`metal-present-check`). So of the eleven rows of the table two have
    a device in a machine that runs, and on another kernel's hypervisor.
  - **Gap, §24.3 virtio-blk** ("Multi-queue, discard, write-zeroes;
    images on TRFS with copy-on-write snapshots"): the one composed disk
    has one queue (`HostMachine.swift:175`, `queues: 1`), offers neither
    discard nor write-zeroes (`Hosts.swift:307`, `:355`: "neither discard
    nor write-zeroes is offered") and is a host file opened by path
    (`DiskImage`), not an image on TRFS. The model itself has the
    features (`Block.swift`, `BlockPCI.swift`).
  - **Gap, §24.2 CPUs** ("Up to the host's count; topology and features
    the configuration selects from the host's"): `HostMachine.run`
    accepts 1 to 254 vCPUs whatever the host has and describes the host
    to `MachineCpuTopology` as the guest itself (`:111` to `:118`:
    "their number is not bound by the host's, so the host is described
    as the guest sees it"), with no selected feature
    (`selectedFeatures: 0`, `cpuFeatures: 0`). The bound and the feature
    selection are in `CpuTopology.swift:70` to `:88`; the composer does
    not give them the host.
  - **Gap, §24.2 Memory** ("ballooning and free-page reporting"): guest
    RAM is one memory object mapped whole (`:135` to `:146`); with no
    `VirtioBalloon` in the machine nothing returns a page.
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
    (`tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ImageInstance.swift:189`),
    which itself has no caller.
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
- Gap: no kernel composition implements `PowerCallHost` and
  `PowerCallUserMemory` or routes the power call numbers to `PowerCalls`
  over a `PowerCallBridge`, so the power system calls do not run in a
  booted kernel yet.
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
  seven helpers over the pinned maps, `ProbeMapLock`, `probeKe