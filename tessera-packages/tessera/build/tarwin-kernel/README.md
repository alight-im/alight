# tarwin-kernel

The composition that links the `tarwin-*` packages into one bootable kernel
image per architecture (Tarwin §7.5), and the kernel's bootstrap from the
§6.6 entry state to its randomized virtual base (§7.6, §13.14).

| File | What it holds |
| --- | --- |
| `build-kernel.sh` | Compiles every kernel package as Embedded Swift (`-no-allocations`) for `aarch64`, `x64` or `rv64`, assembles the architecture package's entry and memory routines (`Entry.S`, `Memory.S`), links position independent with `kernel.ld`, checks the link's stack depth and converts the link with `tarwin-image-link` into the unsigned kernel image. Refuses an image whose physical-stage code reaches data through the global offset table. |
| `stack-depth-{aarch64,x64,rv64}.annotations` | The composition's stack facts for the §8.3 check `build-kernel.sh` runs on the linked image with the architecture package's `tarwin-stack-depth-<arch>` (`TARWIN-K0002`): what the first thread's entry routine calls and, on x64 and rv64, the stated bound of the memory package's recursive tree inserts. The build fails when a call path needs more than 80% of a kernel stack (32 KiB on aarch64, 24 KiB on x64 and rv64), or cannot be bounded. |
| `kernel-profile.pending` | The source files whose §8.1 kernel profile diagnostics (`TARWIN-K0001`, `TARWIN-K0003`, recursion bounds) `build-kernel.sh` reports without refusing. The build runs kcore's `tarwin-kernel-check` over every module of the image, with the architecture package's `kernel-profile.annotations` naming the functions the entry assembly enters where nothing may block; a diagnostic in a file not listed here fails the build. Lines are removed as files become clean; one is added only when a module joins the image with diagnostics it already had on main (IM-038). |
| `firmware/` | The `TarwinKernelFirmware` nested package: the static ACPI table walk (RSDP, the root directory, the MADT with its multiprocessor-wakeup mailbox, and the FADT reset register) of x64's §6.7 processor enumeration and §30.1 reset, and the memory-map ownership proof of the mailbox's ACPI NVS page; kernel-linkable and non-allocating, host-tested in `firmware/Tests` (decisions IM-050, IM-055 and IM-056). |
| `kernel.ld` | The kernel link: the Tessera section inventory in page-separated protection classes, the image boundary symbols, and the storage the bootstrap uses before any allocator exists (table pool, boot record, boot processor block, first contexts and stacks). |
| `Sources/TarwinKernel/Bootstrap.swift` | The bootstrap stages. Physical: decode the TBIB, check the train, admit the placement, seed the stack guard, build the image's tables and the transition window, enable translation, switch to the first thread. Virtual: draw the four startup ranges, map the direct map, drop the transition window, install traps, then run the memory stage and continue on the placed stack. |
| `Sources/TarwinKernel/MemoryStage.swift` | The memory stage: the TBIB memory map validated and carved into the page allocator (`PerCPUBuddySet`), the kernel half's regions recorded (`KernelAddressLayout`), and the first thread's stack, the boot processor's exception stack (`KernelStackTable`, guard pages unmapped) and its control block placed in the randomized kernel-stacks and per-CPU ranges on frames from the allocator. |
| `Sources/TarwinKernel/Scheduler.swift` | The scheduler stage (§12, §17): the machine's clock (`SystemClocks`) and, for each processor, a local timer and a run queue (`TarwinBootstrap`'s `BootCPU`) with its own idle thread and kernel threads, a thread staying on the processor whose queue holds it (IM-041); kernel threads on guarded stacks with shadow-stack storage and machine contexts on frames from the allocator; the first thread becomes the idle thread; a timer interrupt requests thread work, which the trap exit runs on the interrupted thread's stack to reschedule; a thread sleeps for a time of the boot clock or until another wakes it, from any processor: a wake for another processor's thread is a bit in that processor's pending-wake word and a reschedule interrupt (§18.3). |
| `Sources/TarwinKernel/RemoteCalls.swift` | Remote function calls (§18.3, IM-042, IM-043): each processor's `KernelRemoteCallQueue` (kcore), drained by its remote-call interrupt; a thread runs one routine on every processor that schedules and returns when each has run it. On rv64 the heap's large range removes a withdrawn page's translations from every hart this way; x64 uses INVLPGB/TLBSYNC where present and these calls otherwise; aarch64 invalidates with broadcast instructions. |
| `Sources/TarwinKernel/HeapStage.swift` | The heap stage (§14): `tarwin-mm`'s heap (`KernelHeap`) given one extent at the start of the randomized allocator range, sized from the machine's memory, on frames from the page allocator, between unmapped guard pages. The extent's large range is the architecture port's (`TarwinMMPorts`, glue in `Arch*.swift`): only live payloads of allocations above 64 KiB are mapped, so the page on either side of one, and the allocation once freed, fault. A kernel thread owns the quarantine's grace interval, asleep without a deadline until something is freed; a sleepable allocation waits for the quarantine to release memory (`kernelAllocate`); objects are destroyed through the `KernelTypeDescriptor` they were allocated with. Before the kernel goes on, the heap answers a startup check of what §14 states, guard pages included. |
| `Sources/TarwinKernel/Processors.swift` | The processors stage (§6.7): the table of the processors firmware describes (the device tree's, through `tarwin-boot`), and each one beyond the boot processor given a guarded idle stack, an exception stack, a control block in the per-CPU range and a start page, started, and waited for until it reports itself online and its run queue's first thread wakes the startup thread across processors. On aarch64 the start is PSCI `CPU_ON` at the architecture package's secondary entry, which installs the control-flow keys before anything else; `Platform.S` loads the boot processor's EL2 controls and enters the architecture package's translation-enabling routine, the only code mapped at its physical address while processors start; the processor then checks its own features and controls against the boot processor's, installs traps, its interrupt controller interface and its timer's interrupt, and becomes the idle thread of its own run queue. A stop interrupt from a panicking processor makes it record its state and halt (§30.1). On rv64 the start is SBI HSM `hart_start` at the architecture package's secondary entry, which enables the hart's security features and the kernel's translation from a boot block in the start page; the entry's pages and the start page are the only ones mapped at their physical addresses while harts start; the hart then checks its identifier and translation against the boot hart's record, installs its shadow stack and traps, enables its timer and its IMSIC interrupt file's kernel identities, and becomes the idle thread of its own run queue (IM-040, IM-041). |
| `Sources/TarwinKernel/DeviceMemory.swift` | The device tree read in place through the direct map, and device-register mappings (device attributes, never executable) taken downward from the end of the randomized allocator range. |
| `Sources/TarwinKernel/Arch{Aarch64,X64,Rv64}.swift` | Table encodings, translation enabling, contexts, trap installation, exception and interrupt dispatch, and the local timer (GICv3 and the EL2 physical timer; x2APIC and the TSC deadline; the Sstc comparator), each through its architecture package. |
| `Sources/TarwinKernel/ImageBoundaries.swift`, `BootRecord.swift` | Linker boundaries and offset-table rebasing; the record handed between stages. The memory primitives the compiler calls (`memcpy`, `memmove`, `memset`, `memcmp`, `bcmp`) are not here: the image links each architecture package's `Memory.S` (Tarwin §8.2). |
| `Sources/TarwinKernel/Observation.swift` | The kernel log ring and per-CPU trace rings (§28.1, §28.2) in frames of the direct map, kept unattended (they hold their newest records, OB-073) while no service reads them; log lines of the stages, context-switch, interrupt and wake-up trace events timed by the scheduler's Monotonic clock; their tails for the panic record (§28.4). |
| `Sources/TarwinKernel/Panic.swift` | The panic path (§30.1, §28.4): the `tarwin_panic_platform_*` symbols `tarwin-panic`'s entries call. Registers and a frame-pointer backtrace of the panicking processor from its trap frame or from the processor as it runs; the record written by `tarwin-trace`'s capture into the memory map's panic-record extent through the direct map; the previous kernel's cause published at boot; reset through firmware (PSCI `SYSTEM_RESET` on aarch64, the validated FADT reset register with the reset-control fallback on x64, SBI system reset on rv64). |
| `Sources/TarwinKernelAsm/Platform.S` | The leaf routines that path needs and neither Swift nor the architecture packages provide: a snapshot of the caller's registers, interrupt masking, the wait and relax instructions, the firmware call, the x64 time-stamp counter and port write. |
| `boot-check.sh` | Stages an image with `tarwin-image-stage` and boots it under QEMU; passes when the kernel publishes the processors stage without taking an exception (each architecture runs with four processors, `BOOT_PROCESSORS` to change it; on rv64 the staging code is the SBI firmware that starts them and the machine has AIA with an interrupt file per hart); `panic`, `preempt`, `observe`, `guard`, `shootdown` and `lockup` boot the probe variants. On aarch64 and rv64 the kernel is handed the emulated machine's own device tree. |

```
./build-kernel.sh <aarch64|x64|rv64> <output-directory> [train Y.M.W]
./boot-check.sh   <aarch64|x64|rv64> <output-directory> [seed|-] [panic|preempt|observe|guard|shootdown|lockup]
```

`boot-check.sh … preempt` boots the preemption-probe variant
(`TARWIN_KERNEL_PREEMPT_PROBE=1 ./build-kernel.sh …`): two kernel threads
that never yield, each waiting to see the other make progress. It passes
when both did, repeatedly, which only the timer interrupt taking the
processor from one and the run queue giving it to the other can produce.
Every started processor runs the same pair on its own run queue and wakes
the startup thread when it is done; the stage is published when all have.

`boot-check.sh … observe` boots the observation-probe variant
(`TARWIN_KERNEL_OBSERVE_PROBE=1 ./build-kernel.sh …`): the preemption probe
with the context-switch, interrupt and wake-up trace classes on, ending in
a kernel fault. It passes when the kernel that boots after the reset finds,
in the panic record the first one left, a log tail whose newest entry is
the diagnostic the record names and a trace tail holding the context
switches, timer interrupts and wake-ups of the run (§28.4). The wake-ups
are the probe's own: the startup thread's timed waits and the other
processors waking it.

`boot-check.sh … panic` boots the fault-probe variant
(`TARWIN_KERNEL_FAULT_PROBE=1 ./build-kernel.sh …`, the same package objects
with a composition that writes into the first thread's guard page after the
bootstrap unless a panic record is already present). It passes when the
kernel faulted, panicked, wrote its record, reset through firmware, and the
boot after the reset found a committed record and published its cause.

`boot-check.sh` needs QEMU 10.1 or later on `PATH`.

## Forward-edge protection

Every module is compiled with the architecture's landing pads (Tarwin
§13.14): `endbr64` on x64 (`-fcf-protection=branch`, with switch jump tables
off because the entry turns indirect-branch tracking on without NOTRACK),
`bti` on aarch64 (`-mbranch-protection=bti`) and Zicfilp `lpad` on rv64.
No architecture compiles a switch to a jump table: on rv64 that takes
`-riscv-min-jump-table-entries`, because a function optimized for size
ignores `-max-jump-table-size=0`. The link places the entry a failed stack
guard takes, and the function it calls, straight after the entry assembly:
the stack-depth check reads a function ending in its call of
`__stack_chk_fail` as running on into the next one, which must not be the
panic path (IM-036).
`tarwin-image-link --landing-pads required` proves that every code pointer
the image stores names a landing pad, except the two it never branches to
(the trap entry the processor reaches by exception and the code boundary); the build refuses an x64 image holding a NOTRACK
branch. Enforcement: the x64 entry sets IA32_S_CET.ENDBR_EN where CPUID
enumerates IBT; aarch64 maps kernel code as guarded pages under the entry
shim's SCTLR_EL2.BT; on rv64 the handoff enables supervisor landing pads
(menvcfg.LPE; `tarwin-image-stage --machine-entry` does so for QEMU).

## State

Under QEMU 10.1 `-cpu max`, aarch64 and rv64 reach the processors stage:
running at the drawn virtual base on the kernel's own tables with the
image's four protections, direct map mapped non-executable at its drawn
base, transition window dropped, trap vectors installed, physical memory
handed to the page allocator, the boot processor on a guarded stack in the
randomized kernel-stacks range with its control block in the randomized
per-CPU range, its clock taken from the machine's counter, its local timer
ready (on aarch64 through the interrupt controller the device tree names),
the bootstrap continuing on a kernel thread the run queue chose while
the thread that ran the earlier stages is the processor's idle thread, and
the kernel heap established in the randomized allocator range, its
quarantine owned by a kernel thread, having answered the startup check,
and every other processor of the machine started (PSCI on aarch64, SBI
HSM on rv64), running at the kernel's virtual base on its own stacks with
its security features, traps, interrupt interface and timer, reported
online, and scheduling: the first thread of its own run queue ran and woke
the startup thread on the boot processor by a reschedule interrupt.
`boot-check.sh <arch> <dir> - preempt` shows the timer taking the processor
from a thread that never yields, in both directions.
`boot-check.sh <arch> <dir> - guard` boots the guard-probe variant
(`TARWIN_KERNEL_GUARD_PROBE=1 ./build-kernel.sh …`), which writes the last
byte of an allocation above 64 KiB and then the byte after it: the second
write is in the allocation's guard page (§14.4) and passes only when it
faults, the kernel panics, and the boot after the reset finds the record.
`boot-check.sh <arch> <dir> - shootdown` boots the shootdown-probe variant
(`TARWIN_KERNEL_SHOOTDOWN_PROBE=1 ./build-kernel.sh …`, aarch64 and rv64):
an allocation above 64 KiB written on the boot processor is read on every
other one, each sent to it by a remote call (§18.3); it is then freed, the
quarantine settles the withdrawal, and the other processors are sent to
read it again. The check passes only when that read faults on a processor
that had the page's translation cached, and the boot after the reset finds
the record.

On x64 the architecture package's speculation admission decides at trap
installation whether the processor is supported (§5.1). QEMU's emulated
processors enumerate no IBRS, so the kernel refuses them and stays at the
virtual stage; `boot-check.sh x64` can pass only on a processor the
admission accepts (for example under KVM on a host with enhanced IBRS,
`BOOT_X64_CPU="-accel kvm -cpu host"`).

A kernel fault after the memory stage, a failed stack protector check and a
returning kernel thread are panics: `tarwin-panic` runs its sequence over
this composition's platform symbols, the record goes to the panic-record
extent and the machine resets. `boot-check.sh <arch> <dir> - panic` proves
that end to end on aarch64. Before the memory stage a fault takes
`tarwin-panic`'s early path (publish the cause, reset), and a refused boot
still stops the processor.

What is not composed yet:

- A module that does not compile in the kernel profile (`-no-allocations`)
  fails the build unless `TARWIN_KERNEL_PARTIAL=1`, which links without it
  and lists it in `tarwin-kernel-<arch>.excluded`. `TarwinNet` is the one
  left.
- After the processors stage the bootstrap thread sleeps: `tessera.init`
  launch is not wired. Each processor runs the bootstrap run queue, not
  the SMP scheduler: a thread never leaves the processor it was created
  for, and placement, load balancing and migration (§12.5) are not
  composed (IM-041). Threads, stacks and mappings are created on the boot
  processor only; the page allocator, the stack table and the kernel
  tables have one writer, and the heap allocates and frees on the boot
  processor's threads; what it maps in its large range is reachable from
  every processor, and what it withdraws is removed from every processor's
  cached translations (IM-042). Remote calls and large-range translation
  shootdown are composed on x64 too — INVLPGB/TLBSYNC where the machine has
  them, fixed x2APIC vectors otherwise. Secondary processors start on all
  three architectures: on x64 the inventory is the firmware's ACPI tables
  (IM-050) and the start is the ACPI multiprocessor wakeup mailbox where
  the MADT publishes a valid one in ACPI NVS memory, INIT-SIPI-SIPI
  otherwise, both through a copied trampoline and a per-start secondary
  page-table root (IM-051, IM-052, IM-056).
- On aarch64 the heap is tagged when MTE is machine-wide: processors
  publish their own feature evidence before the heap exists, every CPU
  programs the tagged translation controls and synchronous checking, and
  the allocator draws and stores tags through the architecture port
  (§14.3). Elsewhere the heap is the quarantine policy. A sleepable allocation
  waits only for the quarantine: page reclamation and jetsam (§13.10) are
  not composed. Every allocation is charged to the kernel's own job: no
  other job exists yet.
- Thread shadow-stack storage carries the mandatory x64 CET and rv64
  Zicfiss leaf encodings. The x64 boot CPU activates supervisor CET over
  the first thread's storage before scheduling, and an x64 secondary's
  trampoline activates it before the processor's first upper-half
  instruction. aarch64 GCS, an optional machine-wide feature, is not
  composed; there the storage remains ordinary data and unused.
- The kernel log and trace rings (§28.1, §28.2) have no logger or trace
  service reading them. Trace
  classes are off outside the observation-probe variant. No firmware
  error store, watchdog or kernel dump target is composed, so the record is
  in RAM only. On x64 the record's time is zero where CPUID does not state
  the TSC frequency.

Decisions: IM-011 to IM-056 in `../../../tarwin/docs/decisions.md`.
