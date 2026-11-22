# Tarwin specification audit

The living gap ledger between the normative specification,
[`Tarwin.md`](../../tessera/roadmap/Tarwin.md), and what main implements under
`tessera-packages/tarwin/`. One entry per specification section. Paths are
relative to `tessera-packages/tarwin/` unless they start with `tessera/`.

**Audited at main sequence 2180.** Method: every section of the specification
was read, then each clause was searched for, ignoring letter case, in the
sources (not the tests) of every package, and cross-checked against each package's own statement
of what it does not yet prove ([coverage](coverage.md),
[platform ledger](../kcore/PLATFORM.md), package READMEs). A clause recorded
as present was found by name or by its defining constant at the cited file; it
was not re-tested here. A clause recorded as a gap had no source match for the
terms listed in the entry.

## Status words

| Status | Meaning |
| --- | --- |
| Conformant | The section's suite (section 34.1) passes on aarch64, x64 and rv64. Section 1.4 rule 3 accepts nothing less as "implemented". **No section has this status.** |
| Mechanism | The section's rules exist as package code with host tests, but no linked kernel runs them on a target. |
| Partial | Some of the section's rules exist as package code; the listed rules do not. |
| Gap | No implementation of the section's rules was found. |
| Informative | The section states no implementable rule. |

## Overall

1. There is no linked, signed Tarwin kernel that boots to user space. The
   packages are built and tested on the host; `tessera/build/tarwin-stage0`
   builds debug guest objects for QEMU probes. [coverage.md](coverage.md)
   says the same: "Release: blocked".
2. So no section is implemented in the sense of section 1.4 rule 3, and no
   milestone exit of section 36.2 has been met, including W0.
3. The largest gaps by subject, each detailed below: the compiler-checked
   context rules of section 8.1; the AMD SVM world switch, guest-time scaling
   and the guest side (section 23); kernel hook sites for probes and trace
   events (sections 27, 28.2); updates and soft reboot (section 29); lockup
   detectors (section 30.2); NUMA and the allocator's CPU count (section 32).

## Ledger

### §1 Status, scope and rules for implementers — Partial

- §1.4 rule 1 (Swift only, Embedded Swift, strict concurrency): the kernel
  packages are Swift; the freestanding gate is
  `conformance/check-embedded.sh`. Gap: `Tarboot`, `TarwinDevice` and
  `TarwinNet` fail the no-allocation embedded gate; `TRFS` and `TRFSBlock`
  pass it.
- §1.4 rule 3 ("A section is implemented when its conformance tests (section
  34) pass on aarch64, x64 and rv64"): not met by any section.
- §1.4 rule 5 (choices recorded in Appendix B format): met,
  [decisions.md](decisions.md).
- Extra packages not named in §36.1: `tarwin-task`, `tarwin-arch-hosted`.

### §2 Terminology — Informative

### §3 Goals, non-goals and related work — Informative

The goals are measured by section 34.2; see §34.

### §4 Architecture — Mechanism

- §4.2 (what is in the kernel): each listed subsystem has a package.
- §4.3 rule 2 (authority as handles to resources): the ten resource kinds are
  in `tarwin-object/Sources/TarwinObject/Resource.swift:4`.
- Gap: nothing composes the packages into the kernel of §4.1; the user-space
  services of §4.1 (`tessera.init`, Launcher, Namespace, Presence, the compile
  service) do not exist as Tarwin processes.

### §5 Hardware requirements — Partial

- Feature discovery exists per architecture (`tarwin-arch-aarch64`,
  `tarwin-arch-x64`, `tarwin-arch-rv64`: PAuth, BTI, MTE, GCS, CET, LA57,
  Sv48, Zicfiss and others appear in source).
- To verify: one admission check per architecture for §5.1 ("A system whose
  CPUs do not all meet the mandatory column is not supported"). The loader
  has a baseline feature set
  (`tarwin-loader/Sources/TarwinLoader/BaselineFeatureSet.swift`). On
  aarch64 the kernel-side check is `ArmProcessorSetFeatures`
  (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/ProcessorFeatures.swift`):
  it accumulates each CPU's decoded ID registers and `supportsTarwin` is true
  only when every CPU meets the mandatory column. Its call from a linked
  kernel's start-up path is not verified.
- Gap: no run on a reference device (§5.2, §5.3).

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
  section 5.2 facts (Secure Boot, UEFI and ACPI versions, TPM NV state, NVMe
  Identify of the boot disk), admits both CPUs through PSCI, and refuses the
  machine with TARWIN-B0004 because the EDK II builds available here report
  UEFI 2.70 and ACPI 6.3; everything after platform admission has therefore
  not run on that path under firmware. Gaps: no PE32+ application for x64 or
  rv64; UFS boot storage is not read on UEFI; no raw payload for rv64.
- §6.3: configuration parser `tarboot/Sources/Tarboot/BootConfiguration.swift`;
  member inventory (`tessera.init`, `devicekit.manager`, system image root
  hash) `tarboot/Sources/Tarboot/BootSetInventory.swift:165`.
- §6.4: PCR 8 and 9 `tarboot/Sources/Tarboot/ProtectedBootAdmission.swift:112`;
  PCR 10 `tarwin-boot/Sources/TarwinBoot/ProcessMeasurement.swift:34`; PCR 11
  and 12 indices `tarwin-boot/Sources/TarwinBoot/RootMeasurement.swift:4`;
  DICE `tarwin-boot/Sources/TarwinBoot/Dice.swift:25`.
- §6.5: tries and success flag `tarwin-boot/Sources/TarwinBoot/Slots.swift:4`,
  `BootSuccess.swift:16`; rollback counters
  `tarboot/Sources/Tarboot/SoCKernelBootPreparation.swift:77`. Gap: §6.5
  rule 4 ("A recovery boot set lives in its own partition, signed with the
  same chain, and can reinstall both slots"; also §30.3) has only the slot
  selector, no recovery image.
- §6.6: entropy fields `tarwin-boot/Sources/TarwinBoot/BootInfo.swift:16`.
- §6.7: PSCI `tarwin-arch-aarch64/Sources/TarwinArchAarch64/PSCIStart.swift:24`;
  x64 start-up `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:82`; rv64
  `tarwin-arch-rv64/Sources/TarwinArchRv64/SecondaryStart.swift:2`.
- Evidence on a target: one fixed, single-CPU Arm debug run entered the
  kernel at EL2 and extended PCR 10 (coverage.md). No signed `tessera.init`
  start on any architecture.

### §7 Images and the loader — Mechanism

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
- §7.5, §7.6: placement in 2^18 slots `tarboot/Sources/Tarboot/Placement.swift:40`;
  relative relocations `tarboot/Sources/Tarboot/BootLoader/RelativeRelocations.swift:69`;
  independent region slides `tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1471`.
- §7.4: compile-service role and sealed Code objects
  `tarwin-security/Sources/TarwinSecurity/CompileService.swift`; page-in of
  sealed pages through the image BLAKE3 tree
  `tarwin-loader/Sources/TarwinLoader/SealedCodePaging.swift` (policy and
  object state, hosted tests; not yet called by the memory-object or process
  packages).
- Gaps: §7.4: no kernel path creates a `SealedCodeObject` or assigns the
  role yet; the hosted loader still carries its own sealed-code model
  (`tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/Loader.swift:34`).
  §7.6 ("The direct
  map, the allocator's regions and the per-CPU areas are randomized
  separately at startup"; also §13.14): the slide helper exists but
  `tarwin-mm/Sources/TarwinMM/KernelAddressSpace.swift` does not draw one per
  region.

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
  EX-131). To do: the other kernel packages are not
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
  To do: the other kernel packages declare no contexts yet and are not yet
  run through the check.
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
  Gap: no whole kernel image is linked yet, so no kernel build runs the check.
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
  `tests/MemoryRoutinesProbe/run.sh`. To do: the stage-0 build, the
  conformance guest and three probes still carry their own Swift copies
  instead of linking these.
- §8.4: per-CPU base `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:65`;
  `kcore/Sources/KCore/PerCPU.swift`.

### §9 Objects, handles and rights — Mechanism

- §9.2: kind codes `tarwin-object/Sources/TarwinObject/ObjectKind.swift:24`.
- §9.3: handle value layout `tarwin-object/Sources/TarwinObject/Handle.swift:36`,
  table limit `Handle.swift:2`.
- §9.4: `Resource.swift:4`. §9.5: `Entitlements.swift`,
  `tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift`.
- §9.6: observers in arming order `SignalObservers.swift:77`.
- §31 row "Grants and presence": `ObjectHeader.swift:52` strips `Transfer`
  and `Duplicate` from `Presence`.

### §10 System calls — Mechanism

- §10.1: `tarwin-loader/Sources/TarwinLoader/PlainImageBindingInstallation.swift:295`.
- §10.2: per-architecture traps
  `tarwin-syscall/Sources/TarwinSyscall/{Arm64Trap,X64Trap,Rv64Trap}.swift`;
  status word `Entry.swift:28`; sorted call index
  `tarwin-syscall/Sources/CallIndex/Catalogue.swift:67`.
- §10.3: `tarwin-syscall/Sources/TarwinSyscall/UserCopy.swift`.
- §10.4: time page `tarwin-time/Sources/TarwinTime/TimePage.swift:21`.
- §10.5: ring bounds `tarwin-ipc/Sources/TarwinIPC/Ring.swift:21`; polling
  `tarwin-ipc/Sources/TarwinIPCObservers/PortCalls.swift:94`.
- On a target: `tarwin-syscall/tests/UserTrapProbe/run.sh` enters an
  unprivileged process under QEMU on aarch64, x64 and rv64; its system
  calls reach the trap decoders, `dispatchCall`, `HandleCalls` and
  `UserCopy`. It checks the result registers and preservation of every
  other register (§10.2), InvalidArgument for a faulting buffer (§10.3)
  and termination for a call outside LibTessera's code (§10.1).
- Gap: that probe's entry code is its own; the traps are not installed by
  `tarwin-arch-*` in a linked kernel, and only the handle calls have been
  made from a user process.

### §11 Processes, jobs and threads — Mechanism

- §11.1: policies `tarwin-object/Sources/TarwinObject/JobTree.swift:10`;
  freeze `tarwin-task/Sources/TarwinTaskCore/JobFreeze.swift`.
- §11.2: `tarwin-task/Sources/TarwinTaskTransport/TaskSpawner.swift:191`;
  pointer-authentication keys
  `tarwin-security/random/Sources/TarwinProcessKeys/ArmProcessKeys.swift:7`.
- §11.3: guard size `tarwin-task/Sources/TarwinTaskCore/ThreadSpawnLayout.swift:27`.
- §11.4: handler chain `tarwin-object/Sources/TarwinObject/ExceptionDelivery.swift:80`;
  backtrace `ExceptionBacktrace.swift:22`. Rule 2's runtime codes
  (`TIR-RT-0012`, `-0013`, `-0014`, `-0021`, `-0032`, and the trap-site code)
  come from the fault cause: `ExceptionDelivery.swift:24`,
  `tarwin-task/Sources/TarwinTaskCore/ExceptionRouting.swift:25`.

### §12 Scheduling — Mechanism

- §12.2: fairness and starvation bound
  `tarwin-sched/Sources/TarwinSched/BootstrapCPU.swift:124`.
- §12.3: 90% admission `Reservation.swift:8`. §12.4: `WorkInterval.swift:4`.
- §12.5: donation in `tarwin-sched` and `tarwin-ipc`. §12.6:
  `FirmwareModel.swift:2`. §12.7: `SchedulerHeart.swift:200`. §12.8:
  `PowerAndBalance.swift:511`. §12.9: `PreemptionBudget.swift:17`; on
  aarch64 the exception exit path moves a frame to the interrupted thread's
  kernel stack and runs thread work there (decision AA-046,
  `tarwin-arch-aarch64/tests/PreemptionProbe/run.sh` preempts kernel and
  user threads and sleeps in a system call on QEMU).
  `tarwin-sched/tests/Aarch64SchedulingProbe/run.sh` runs kernel threads
  under `SchedulerHeart` on that path on QEMU, preempted only by the EL2
  timer programmed from the scheduler's next event and the timer queue's
  next wake (TS-108): no timer interrupt for a lone or idle CPU, equal and
  weighted shares, a higher class running at once on wake, the Default
  starvation bound, deadline releases ahead of UserInteractive, budget
  exhaustion and the 90% refusal. Gap: x64 and rv64 have no such path, and
  the probe is one CPU with kernel threads only. §12.10:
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
- Gaps: §12.11 targets are unmeasured (no target run). The aarch64 probe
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

### §13 Virtual memory — Mechanism

- §13.1: address-space identifiers across `tarwin-mm` and the arch packages.
  §13.2: `tarwin-mm/Sources/TarwinMM/LargePages.swift`. §13.3:
  `MemoryObject.swift:5`. §13.6: LZ4 and zstd recompression
  (`MemoryBackingProviders.swift:3`, `Zstd.swift`). §13.7: `Swap.swift:224`.
  §13.8: purgeable state in `MemoryCalls.swift`. §13.10: `Pressure.swift:14`,
  `:93`. §13.11: `AllocatorStructure.swift:159`. §13.12:
  `SharedVirtualMemory.swift:4`. §13.13: `Footprint.swift`. §13.14:
  `KernelAddressSpace.swift:4`.
  §13.9: entropy by region `AddressSpace.swift:1583`, slide `:1511`.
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
- Gap: no architecture trap handler decodes its syndrome into `PageFault`
  and calls that entry, or the stack diagnosis, in a running kernel.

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

### §15 Synchronization — Mechanism

- §15.1: `kcore/Sources/KCore/{Locks,RwLock,SeqLock,SleepLocks,InterruptLocks}.swift`;
  lock-order cycles `LockOrder.swift:5`.
  `tarwin-sync` holds the primitives the object and call layers use:
  per-CPU epoch reader slots `tarwin-sync/Sources/TarwinSync/Epoch.swift:30`
  (SY-017), deferred reclamation `EpochReclaim.swift`, and the epoch entry of
  §9.3.4's handle lookup `TarwinSyncObjects/HandleEpoch.swift:8`.
- §15.2: `tarwin-sync/Sources/TarwinSync/WaitAddress.swift:17`.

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
- §16.5: `tarwin-ipc/Sources/TarwinIPC/ChannelCallTable.swift:32`; the
  guest's `ipc.cancel` and `ipc.peer-death` cases run it on QEMU machines.

### §17 Time and timers — Mechanism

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
- §18.2: `tarwin-device/Sources/TarwinDevice/InterruptCall.swift:44`.
- §18.3: `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:1444`,
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/Invalidation.swift`.
  Remote function calls queue in kcore
  `kcore/Sources/KCore/RemoteCall.swift` (KC-024). On aarch64
  `tarwin-arch-aarch64/tests/IPIProbe/run.sh` sends reschedule, remote-call
  and stop IPIs between two QEMU CPUs through
  `ArmGICRedistributorMMIO.installKernelIPIs` and `armSendKernelIPI`
  (AA-048): stop is delivered while the target masks ordinary interrupts
  and the stopped CPU is then off. To verify: the scheduler and the
  shootdown path posting to these queues in a linked kernel.
- §18.5: page retirement `tarwin-mm/Sources/TarwinMM/PageHealth.swift:4`.
  Arm error classification
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/RAS.swift:250`. To verify:
  the termination reason `MemoryError` of §18.5 reaching a process; it is not
  named in `tarwin-mm`, `tarwin-object` or `tarwin-task`.
- Gap: interrupt delivery to a driver process has not run on a target
  (coverage.md: "IRQ delivery … remain open").

### §19 Device access and the kernel side of DeviceKit — Partial

- §19.1: hardware registry and unplug
  `tarwin-device/Sources/TarwinDevice/HardwareRegistry.swift:42`. ACPI namespace
  enumeration by an AML interpreter checked against ACPICA
  `AcpiDevices.swift` (`devices`), `AcpiNamespace.swift` (`load`) (DV-085,
  DV-086); PCI wired-interrupt routing from `_PRT` `AcpiRouting.swift`
  (DV-090); device tree `FirmwareMmio.swift`. **Gap:** no composition yet
  feeds the ACPI inventory and routing into the registry on a booted
  machine; interrupt link devices are read, not programmed.
- §19.2: write filter `PciConfigWriteFilter.swift:13`; power and reset
  `PowerReset.swift:6`; firmware calls `FirmwareCall.swift:6`.
- §19.3: cache policies `kcore/Sources/KCore/CachePolicy.swift:7`.
- §19.4: random IOVA and invalidation before reuse
  `tarwin-device/Sources/TarwinDevice/Dma.swift:9`; peer DMA `PeerDma.swift:15`;
  Intel VT-d tables. SMMUv3 `Smmuv3.swift`, RISC-V IOMMU `RiscvIommu.swift`,
  AMD-Vi `AmdVi.swift` and `Ivrs.swift` (DV-088), with v2 tables and
  PASID process contexts in `AmdViShared.swift` (DV-089). **Gap:** no
  backend services device page requests (PRI), so a shared process page
  must be pinned; AMD-Vi interrupt remapping is not implemented; the
  AMD-Vi bit layouts are unverified against hardware.
- §19.5: see §37 A.4. §19.6: backoff
  `tarwin-device/Sources/TarwinDeviceKit/RestartBudget.swift:20`; replay
  `tarwin-block/Sources/TarwinBlock/PortBlockQueue.swift:131`. Gap: the
  restart times of §19.6 (500 ms and 1 s) are unmeasured.

### §20 Storage — Partial

- §20.1: operations `tarwin-block/Sources/TarwinBlockWire/Records.swift:7`.
  §20.2: `tarwin-block/Sources/TarwinBlock/Queue.swift:282`, its index
  `QueueIndex.swift`, checked against the rule in
  `tarwin-block/tests/TarwinBlockTests/SchedulerModel.swift`.
- §20.3: `trfs/Sources/TRFS/EncryptedVolume.swift:86`, sector encryption
  `XtsSector.swift`; the kernel volume's path through scheduler and ring to
  a driver that receives only ciphertext, with a power cut at every device
  write, `trfs/Sources/TRFSBlock/BlockChannel.swift`,
  `trfs/tests/TRFSBlockTests/BlockVolume.swift`. §20.4: `trfs/Sources/TRFS/ScopedLookup.swift:17`,
  `NodeCapabilities.swift:427`.
- TRFS.md index: `trfs/Sources/TRFS/SnapshotIndex.swift`, held equal to the
  record chain in `trfs/tests/TRFSTests/SnapshotIndex.swift`; sector reads
  per operation in `trfs/tests/TRFSTests/IndexScaleBenchmarks.swift`.
- §20.5: wire operations, including extended attributes,
  `trfs/Sources/TarwinFsWire/Record.swift:6`, `:22`.
- Gap: TRFS's write path (`trfs/Sources/TRFS/MountedWrite.swift`) is small
  next to TRFS.md; the guests mount a read-only plaintext fixture only
  (coverage.md).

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
  application 0; §21.6 targets are unmeasured.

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
- Gap: the donation and deadline paths run against a host scheduler
  observer, not blocked kernel threads on a target.
- Evidence on a target: `conformance/check-gpu-guest.sh` boots the
  conformance guest on the aarch64, x64 and rv64 QEMU machines and runs
  memory charging, the device-local aperture, fences (waiters on other
  processors, donation, cancellation, removal), GPU address spaces, the
  user-mode queue pair across two processors with a corrupted producer
  position, presentation deadlines, and Ember presenting through the
  paravirtual GPU with the device model and compositor path on a second
  processor. Emulator evidence only. The waiters there are processors
  parked on the fence, not threads of a kernel scheduler, and
  `gpu.doorbell-revocation` has no on-target case: the image runs without
  an address space, so the write-only uncached mapping and its revocation
  are evidenced only by the mock VM (coverage.md).

### §23 The hypervisor — Partial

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
- Gaps: the `tvmm` executable still runs on Apple's Virtualization framework
  (`tvmm/Sources/tvmm-cli/VZRunner.swift:4`); no guest has run through the native
  backend on a booted Tarwin (§24.1): the system-call binding exists and is
  checked against the kernel's call providers, but the executable does not
  yet compose it and the machine owner with a LibTessera gate, guest RAM
  and threads; x64 application processors are not yet started
  through the in-kernel local APIC's INIT/SIPI path; §24.2's UEFI firmware with Secure Boot for other guests
  has no source match in `tvmm`; Venus (§24.3) is absent;
  §24.5 Android has hosted tests only.

### §25 Security — Partial

- §25.2: gated writer `tarwin-security/Sources/TarwinSecurity/GatedWriter.swift:2`;
  record layouts and write invariants for code-signing state, entitlement
  records and rights of resources
  `tarwin-security/Sources/TarwinSecurity/ProtectedRecords.swift` (SE-049);
  page-in against a protected code-signing record
  `tarwin-loader/Sources/TarwinLoader/ProtectedCodeSigningState.swift` (LD-120);
  PKS access `tarwin-arch-x64/Sources/TarwinArchX64/ArchitecturalPrimitives.swift:71`.
- §25.3: page-in verification
  `tarwin-loader/Sources/TarwinLoader/NativeCodeFaultState.swift:23`;
  revocation `tarwin-security/Sources/TarwinSecurity/Revocation.swift:1`.
- §25.6: `tarwin-security/Sources/TarwinSecurityService/TpmAttestationQuote.swift:203`.
  §25.7: key objects `tarwin-security/Sources/TarwinSecurity/Keys.swift:14`;
  in-kernel keyring and its operations
  `tarwin-security/Sources/TarwinSecurity/Keyring.swift:60`.
  ML-DSA-65 key generation and signing for kernel-held keys
  `tarwin-security/Sources/TarwinSecurity/MLDSA65Signing.swift:1`.
- §25.8: prediction barrier on process switch
  `tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:431`.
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
  the probe's, not the panic package's. No speculative-execution suite
  exists.
- Gaps: no kernel path yet keeps its state in the protected records of
  §25.2: process start does not allocate a code-signing or entitlement
  record, and `tarwin-object`'s `ResourceDirectory` and entitlement masks
  are ordinary kernel memory; §25.8 "Core scheduling: SMT siblings run threads of the same job or
  idle" (see §12); the stack protector of §25.2 has a
  runtime and a build gate
  (`tarwin-security/stack-protector/StackProtectorRuntime.swift`,
  `tarwin-security/check-stack-protector-embedded.sh`), but every kernel
  build script still passes `-Xfrontend -disable-stack-protector` (for
  example `conformance/e2e/build-guest.sh`), no kernel boot path calls
  `installKernelStackGuard`, and the panic package does not define
  `tarwin_stack_check_failed`; the compile-service role of §25.3 rule 1 is
  not wired into process start (see §7).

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
- Gap: no kernel composition implements `PowerCallHost` and
  `PowerCallUserMemory` or routes the power call numbers to `PowerCalls`
  over a `PowerCallBridge`, so the power system calls do not run in a
  booted kernel yet.
  On the three QEMU machines the conformance guest implements
  `SuspendPlatform` (`conformance/guest/Sources/GuestCases/Power.swift`,
  hardware in `conformance/guest/Sources/GuestPlatform/Idle.swift`) and
  `conformance/check-power-guest.sh` runs the 10,000 cycles of §34.1 there:
  secondaries parked in WFI/HLT and resumed by IPI, the boot processor idle
  until its wake timer interrupt.
- Gap: no suspend or wake on a reference device. No board implements
  `SuspendPlatform`, so memory self-refresh, device power states, drain and
  wake by device interrupt or network pattern have not run on hardware; the
  emulated machines have a wake timer only. `power.wake` and `power.thermal`
  have no on-target case.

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
  **Gap:** nothing links a verified module's helper calls into the static
  probe image, the kernel exports no helper entry points, and no
  architecture port turns a trap inside a probe image into a failed hit.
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
  **Gap:** no booted kernel image constructs it yet; the scheduler,
  system-call, block and file sites are adapted, the page-fault, interrupt,
  network, fence and audit paths do not call their report functions.
- Network hook seams: `tarwin-net/Sources/TarwinNet/PacketFilter.swift`
  (packet filter, NET-026) and `EndpointFilter.swift` (endpoint filter,
  NET-034) take the handlers a `ProbeHookPoint` supplies; the composition
  that registers the points and passes `filterPacket`/`filterEndpoint` as
  those handlers is not built yet.
- **Gap:** `tarwin-net` and `tarwin-object` register no
  `ProbeHookPoint` and raise no event for one, so §27.3's packet and
  endpoint filters and security audit do not fire in a kernel path.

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
- **Gap:** no booted kernel image constructs the observer and maps the ring
  regions into a trace service; the interrupt, page-fault,
  network and fence paths do not call their emit functions yet.

### §29 Updates and soft reboot — Gap

- §29.1 and §29.2: no update service and no snapshot activation were found.
- §29.3: only the PCR 12 index exists
  (`tarwin-boot/Sources/TarwinBoot/RootMeasurement.swift:11`). Loading and
  verifying the new boot set in reserved memory, quiescing devices, and the
  jump "through a reserved trampoline into the new kernel" have no code.

### §30 Panics, watchdogs and recovery — Partial

- §30.1: panic causes `tarwin-trace/Sources/TarwinTrace/Diagnostics.swift:48`
  and `tarwin-panic/Sources/TarwinPanic/PanicCause.swift`; the
  stop/record/reset sequence `tarwin-panic/Sources/TarwinPanic/PanicCoordinator.swift`;
  record orchestration `PanicOrchestration.swift`.
- §30.2 rule 1: servicing tied to scheduling progress
  `tarwin-panic/Sources/TarwinPanic/Watchdog.swift`; drivers for the Arm
  generic watchdog (`GenericWatchdog.swift`, and
  `tarwin-arch-aarch64/Sources/TarwinArchAarch64/GenericWatchdog.swift`),
  the chipset watchdog (`ChipsetWatchdog.swift`, ACPI WDAT) and the SoC's
  (`SoCWatchdog.swift`, DesignWare APB), all in `tarwin-panic`.
  Rule 2: detectors `tarwin-panic/Sources/TarwinPanic/Lockup.swift`;
  classification `tarwin-time/Sources/TarwinTime/Counters.swift:72`.
  Rule 3: `tarwin-panic/Sources/TarwinPanic/CriticalServices.swift`.
- §30.3: repair, reinstall, erase and export rules
  `tarwin-panic/Sources/TarwinPanic/Recovery.swift`.
- Gaps: no booted kernel calls any of this: the watchdog drivers have run
  only against host models, rule 2's detectors are not driven by a timer or
  NMI in a running kernel, and the panic sequence has no `PanicPlatform`
  composition. §30.3: no recovery boot set (see §6).

### §31 LibTessera on Tarwin — Partial

- Kernel side present for objects, ports, memory, threads, time, events,
  channels, processes, endpoints, fences, wake locks and random
  (`tarwin-security/random/Sources/TarwinRandomCore/Stream.swift:39`,
  generation reseed `Epoch.swift:32`); call providers under
  `tarwin-syscall/providers/Sources/TarwinKernelCalls/`.
- Gap: "Tarwin is LibTessera's native backend": LibTessera's native backend
  (§36.1 "Separate") is not in this tree, and no LibTessera call has reached
  the kernel on a target.

### §32 Limits — Partial

- Enforced in source: handles (`tarwin-object/Sources/TarwinObject/Handle.swift:2`),
  channel queue, ring entries, CPUs in the scheduler and the allocator
  (see §14), probe budget. Threads per process: default and policy ceiling
  `tarwin-object/Sources/TarwinObject/JobTree.swift` (`ThreadLayout`), applied
  to a job that states no width at
  `tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift`
  (`JobPolicyWire.limits`, EX-130), enforced at thread admission
  `tarwin-object/Sources/TarwinObject/ProcessExecution.swift` (`join`).
- **Gaps:** "NUMA nodes | 64": no NUMA code anywhere (only the conformance
  catalogue key).

### §33 Versioning — Partial

- Rule 3: Driver API window check
  `tarwin-device/Sources/TarwinDeviceKit/Launch.swift:61`. Rule 6:
  [`TARWIN-CHANGES.md`](../TARWIN-CHANGES.md).
  Rule 4: the 52-train window `tarwin-boot/Sources/TarwinBoot/TrainWindow.swift:39`.

### §34 Conformance and performance — Gap

- The collection and checking harness exists (`conformance/`, see its
  README). It states that host and QEMU results "are not … §34 suite passes".
- §34.1: no suite has run on a reference device. On aarch64, x64 and rv64
  QEMU machines the conformance guest (`conformance/guest`) runs 18 of the
  21 §32 limit cases and eight Objects and IPC cases against the kernel
  packages; that is emulator evidence about the packages, not a suite pass.
  §34.2: no gate has been measured against Linux.

### §35 Diagnostics — Partial

- Every code is catalogued with its response
  (`conformance/Sources/Acceptance/DiagnosticDefinitions.swift`).
- Run-time reporting of a code with its subject and detail through the
  kernel log ring, including `TARWIN-D0002`'s cause:
  `tarwin-trace/Sources/TarwinTrace/DiagnosticReport.swift`.
- `TARWIN-K0001` and `TARWIN-K0003` are produced by `tarwin-kernel-check`
  (`kcore/Sources/tarwin-kernel-check/main.swift`, see §8), so far run on kcore and
  `tarwin-arch-aarch64` only.
- Gap: `TARWIN-D0001` to `-D0003` appear almost only in the catalogue: the device
  paths do not yet call the report.

### §36 Implementation plan — Partial

- §36.1: every named package exists. Layering is by SwiftPM dependencies
  (`kcore/Package.swift:8` has none).
- §36.2: no milestone exit has been met. W0's "Boots to a kernel … self-test
  on QEMU" is approached by the stage-0 debug guests but not by a signed
  boot through `tarboot`.

### §37 Appendix A: layouts — Mechanism

- A.1: `tarwin-boot/Sources/TarwinBoot/BootInfo.swift`. A.3:
  `tarwin-syscall/Sources/TarwinABI/Registers.swift`. A.4:
  `tarwin-ipc/Sources/TarwinIPC/Ring.swift`. A.5:
  `trfs/Sources/TarwinFsWire/Record.swift` (see §20 for the open check).

### §38 Appendix B: decisions — Mechanism

- TW-023 (Swift only) holds for the kernel packages. TW-002 is superseded.
- Train-specific choices are in [decisions.md](decisions.md).

## Corrections made to the specification

| Date (main sequence) | Section | Correction |
| --- | --- | --- |
| 2173 | §4.3 rule 3 | Verified boot is section 6.4, not 25.6 |
| 2173 | §6.2 step 2, §7.2 step 1, §25.3 table | Trust stores are section 25.3; standard installations are section 25.5 |
| 2173 | §10.4 | Rings are section 19.5 and doorbells section 22.3, not 19.6 |
| 2173 | §8.1, §8.2, §8.4, §14.1, §14.2 | Replaced terms of the superseded TIR kernel profile (`no_fp_regs`, `nounwind`, `percpu` attribute, `std`, `heap.alloc.*`, `typeid`) with their Embedded Swift meaning (TW-023) |

## Open questions about the specification

1. §1.2 names `TIR.md`, `TVISA.md`, `LibTessera.md` and `MosaicDisplay.md`,
   which are not in `tessera/roadmap/`; the LibTessera interface there is a
   PDF and `16-libtessera.md`.
2. §36.1 does not name `tarwin-task` or `tarwin-arch-hosted`, which exist.
