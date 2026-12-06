import DocKit

/// Cross-package platform implementation and validation status contract.
///
/// Converted from `tessera-packages/tarwin/kcore/PLATFORM.md`. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
/// The conversion preserves the source prose, tables, links and command
/// blocks as DocKit markdown nodes, represents lower-level headings as typed DocKit headings and
/// represents the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped.
@DocPage(title: "Platform implementation status — 26.11.1", path: "tarwin/validation/platform-implementation-status")
enum PlatformImplementationStatus {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        The eight Swift packages keep freestanding source under `Sources/` and hosted tests under `tests/`. Run from the repository root on macOS using a Swift 6.4 toolchain:

            sh tessera-packages/tarwin/platform-tests.sh

        Set `SWTPM_REPLAY=1` (requires swtpm) and `QEMU_TREES=1` (requires QEMU aarch64/riscv64 and dtc) for interop tests. Set `EMBEDDED_SWIFTC` to the swift.org release toolchain's swiftc to build the W1 dependency graph in Embedded mode, then compile the selected platform and composition sources separately with allocations forbidden for AArch64, x64 and RV64. The check excludes the Darwin-hosted backend. It does not claim all transitive dependencies or a linked kernel are allocation-free. Xcode's bundled toolchain may lack the bare-metal standard library modules.

        | Package | Portable code exercised by the host programs | Not implied |
        | --- | --- | --- |
        | kcore | Explicit-context allocator surface, machine-word and raw-pointer atomics whose exchange, compare-exchange, arithmetic and bitwise forms cover relaxed, acquire, release, acq_rel and seq-cst ordering, standalone memory-ordering fences, exact little- and big-endian fixed-width byte access, bit and checked arithmetic, flat fixed bitmaps plus `FixedSummaryBitset` two-tree selection whose mutation and first-set/first-clear cost does not scan leaf storage (KC-031), fixed/intrusive collections, atomic shared bitmaps including compare-exchanged contiguous allocation runs and `KernelAtomicSummaryBitset` processor-shared two-counter-tree first-set/first-clear/claim selection whose mutation and validated selection cost does not scan the bitmap width after summary repair (checked against a reference bitmap under churn, for exactly-capacity unique claims under four-thread contention, and for mutation/selection cost that does not follow bitmap width), single-producer/single-consumer fixed rings, spin and sequence locks (the test-and-set and ticket spin locks are proven to admit exactly one owner under four-thread contention and to admit staggered waiters in exact FIFO ticket order, and the sequence lock is proven never to present a torn or mixed publication to concurrent readers while one or two writers publish coupled state), the scheduler-backend sleeping mutex and writer-preference reader-writer lock whose exclusive-owner handoff retires the auxiliary owner token before admitting a successor, one-shot completion and condition wait-queue state machines, per-CPU storage and epoch reclamation, and linear fixed-storage static call-graph stack-depth analysis for acyclic graphs and for recursion under stated bounds, direct or through a call cycle (KC-026; checked against a transitive-closure model on 2,000 random graphs). `KernelHashMap`, the allocating integer-keyed map with explicit allocation context, is checked against a reference dictionary under churn, for unchanged state after a refused growth, and for lookup time that does not follow table size. The §8.1 kernel profile check (`tarwin-kernel-check`, `tests/check-kernel-profile.sh`) reads the compiler's SIL and refuses `@AnyContext` code that calls sleeping code, applies a function value whose context is not declared (including a value formed by thickening, conversion or partial application), or builds sleeping allocation flags (`TARWIN-K0001`); distinguishes parameters declared non-escaping at the callee boundary (the only parameters a nonblocking callee may invoke) from escaping opaque values, preserving that parameter identity through representation conversions while refusing a locally noescape-converted escaping parameter or a partial application as undeclared context; checks non-escaping closures handed to direct, witness-dispatched, closed-class-dispatched or statically proven indirect `@AnyContext` callees, with fail-closed provenance through local memory and representation conversion chains; treats body-less declarations from unanalysed user modules as sleepable rather than mistaking them for the Embedded Swift core library; checks stored-property accessors in the context that reaches them; also refuses an `unsafe` expression without an invariant comment (`TARWIN-K0003`), floating-point types outside `@KernelFloatingPoint` functions and recursion without a stated bound, including cycles reached through closed-world witness/vtable dispatch or a locally formed function value whose provenance is known; every kcore and `tarwin-arch-aarch64` function declares its context, both are compiled with strict memory safety and pass the check (`tarwin-arch-aarch64/tests/check-kernel-profile.sh` checks the aarch64 package as Embedded Swift for aarch64). `build-kernel.sh` runs the check over all modules of the linked kernel on each architecture and holds the function the aarch64 vector calls (`entry` annotation) to `@AnyContext` as a root (KC-028). `KernelRemoteCallQueue` carries section 18.3 remote function calls: caller-owned requests on a per-CPU lock-free queue that tells the sender when an IPI is needed (KC-024); checked for order, reuse, four concurrent senders without a lost interrupt, and per-call cost that does not follow queue length. `ContextIDGenerations` is the section 18.3 address-space identifier allocator (KC-025): a lock-free switch within a generation, one locked assignment per address space per generation, and one local flush per CPU when a generation ends; checked against a model TLB under random and four-thread concurrent switching and for slow-path work that does not follow the number of address spaces (1,120,000 over 65,536 identifiers). | A kernel image whose every source file keeps the profile: the kernel build runs the check over the whole image (KC-028) and refuses a new diagnostic, but the files listed in `tessera/build/tarwin-kernel/kernel-profile.pending` still carry reported ones, among them the composition's callees of the aarch64 exception dispatch; the x64 and rv64 exception dispatches are not named as entries, a production scheduler backend, compiler-emitted frame/call-graph input wired into the build or a linked kernel-standard-library image |
        | tarboot | Slot choice, counter transition calculation, version floor, TIRA members, UEFI table CRCs, descriptor ordering, exit retry semantics | Writing firmware variables, verifying member hashes or release signatures, recovery entry |
        | tarwin-boot | Little-endian TBIB revision 1 encoder, streaming decoder, sorted memory map validation, SHA-256 TPM extend and TCG Event2 bytes, flattened device tree RAM and static reservations | Physical address ownership, train history validation, live CRB/TIS or DICE, CPU entry |
        | arch packages | Stage-one user leaf descriptors and walk indices for the ordinary page granule on each ISA; aarch64 also constructs the privileged non-executable direct map from 32 MiB level-two blocks (the only block size of the 48-bit descriptor format; decision AA-043), and under FEAT_LPA2 the 52-bit descriptor format with a 2^52 kernel half and 64 GiB level-one blocks (decision AA-059) and feature-aware exact broadcast TLB invalidation plans with mandatory single-page fallback, including stage-two leaf and FEAT_TLBIRANGE forms whose exact IPA-interval plans fall back at LPA2 alignment and BADDR encoding boundaries. aarch64 also composes machine-width-validated GICv3 ITS command-queue entries in both architectural target forms (physical redistributor bases and processor numbers), exact command-ring offset and backpressure arithmetic, and GITS_BASER read-back table geometry. aarch64 bare-metal QEMU probes execute kernel/secondary entry, context switches, control-flow initialization, nested exception vectors, user copies, lazy non-streaming SVE z/p/FFR state save/restore, a secondary-CPU PSCI AFFINITY_INFO/CPU_OFF transition, and a GICv3 PPI interrupt through acknowledge/mask/priority-gate/EOI/deactivate. `tests/PreemptionProbe/run.sh` runs the package's Swift code and kcore as a small kernel on QEMU: EL2 timer interrupts through the GICv3 preempt two kernel threads and a user thread round-robin, a system call sleeps in its handler, each on the interrupted thread's own kernel stack (decision AA-046), and a kcore interrupt-masking spin lock holds a due interrupt off for its critical section. SME SVCR, streaming z/p and ZA/ZT lazy-state primitives are implemented; `tarwin-arch-aarch64/tests/SMEStateProbe/run.sh` executes their round trips and mode validation on a QEMU whose CPU has FEAT_SME2 (reported as not run on an older one). Cross-assembled aarch64 exception entry applies the per-CPU §25.8 branch-history mitigation (CLRBHB, branch loop or SMCCC workaround 3) resolved from the CPU-model table; `tests/SpeculationEntryProbe/run.sh` runs every form from EL0 on QEMU with an EL3 firmware stand-in. The aarch64 stack-depth tool computes the deepest call path of a linked ELF image and fails with `TARWIN-K0002` above 80% of the stack; `tests/check-stack-depth.sh` proves exact depths, the boundary and each refusal on fixtures, checks `Entry.S` as the context-switch probe links it, and checks compiled Swift: the live-translation probe image (the architecture package and kcore as Embedded Swift kernel objects, linked in the upper half). aarch64 live-entry replacement is classified into store, store-then-invalidate or break-before-make and sequenced; a model TLB over 200,000 random replacements never holds conflicting translations. `tests/LiveTranslationProbe/run.sh` runs the translation code on QEMU's walker: Embedded Swift built as kernel code enters at EL2 with the MMU off, builds the kernel root (W^X image pages, three 32 MiB direct-map blocks) and the transition root, turns translation on through `armEnableTranslation`, retires the identity map, and then proves each direct-map block against a small-page alias of its frame, write and execute faults by syndrome, and four live edits of a lower-half leaf (permission downgrade, frame change by break-before-make, unmap, map) by what the address reads and whether it faults after each sequence. `tests/LPA2TranslationProbe/run.sh` runs the FEAT_LPA2 regime on a QEMU whose CPU implements it: the 52-bit descriptor format, a 2^52 kernel half, a 64 GiB level-one direct-map block, 52-bit-format leaves and range invalidation. The same probe then switches two lower-half roots that map one address to different frames through the scheduler form of `switchArmUserRoot`, each under an ASID from the generation allocator (AA-050), runs more address spaces than the machine has ASIDs so a new generation starts, and checks TTBR0_EL2 and what the address reads after every switch. `tests/ShootdownProbe/run.sh` runs such edits with a second QEMU CPU in the address space under the same ASID (decision AA-055): a local-only invalidation leaves that CPU reading the old frame, and the broadcast sequence or plan (single page and range form) brings it to the new frame, a permission fault or a translation fault. aarch64 reads the interrupt controller, generic timer interrupts and watchdog from an ACPI MADT and GTDT or from a device tree into one description (AA-064; checked against the tree QEMU generates for `virt`). The aarch64 kernel IPIs are installed and sent by the package (AA-048); `tarwin-arch-aarch64/tests/IPIProbe/run.sh` proves reschedule, remote calls and a stop through the ordinary interrupt mask between two QEMU CPUs. `tarwin-arch-aarch64/tests/LPIProbe/run.sh` programs QEMU's ITS and LPI tables with the package and takes ITS-translated events as LPIs through delivery, masking, disabling, CLEAR and unmapping (AA-049). `tarwin-arch-x64/tests/ShootdownProbe/run.sh` runs live edits with a second QEMU CPU in the address space (AX-055): an invalidation on the editing CPU alone leaves the other reading the old frame, and the request sent to it as a remote-call IPI brings it current, also for a PCID it does not have installed (on a CPU with PCIDs, the host's under KVM). `tarwin-arch-rv64/tests/ShootdownProbe/run.sh` does the same with two QEMU harts (AR-064), where every invalidation travels by IPI because rv64 fences are hart-local, with SFENCE.VMA and, on a QEMU that has Svinval, SINVAL.VMA. `tarwin-arch-aarch64/tests/KernelDebugProbe/run.sh` debugs a kernel on QEMU through the package (AA-066): it resets the debug registers, takes a placed BRK, steps four kernel instructions, and stops at a hardware breakpoint and at byte-select and block watchpoints before the matched instruction runs, not while debug exceptions are masked and not after a reset. `tarwin-arch-aarch64/tests/KernelDebugSMPProbe/run.sh` starts a second QEMU CPU through the production secondary entry, intersects the two debug-feature decodes, and runs one breakpoint and one watchpoint from a single replicated set on each CPU. Written-instruction cache synchronization is an architecture primitive that derives cache-line geometry from `CTR_EL0` and performs the clean/invalidate/barrier sequence over an exact range (AA-085); host arithmetic tests and the cross-assembled link/order check cover it. | Live page-table edits on physical CPUs or with more than two CPUs, a shootdown driven by the scheduler in a linked kernel, guarded-layout (permission indirection) execution, complete TLB maintenance, x64/rv64 instruction execution, SME execution proof on physical CPUs (the QEMU proof needs a CPU model with FEAT_SME2), driver interrupt objects or physical interrupt controllers, measured effectiveness of the branch-history mitigation on physical cores, firmware idle states on physical PSCI firmware or entered from a kernel idle loop (`FirmwareIdleProbe` runs PSCI `CPU_SUSPEND` with a power-down state against an EL3 stand-in on QEMU; AA-056), a linked kernel that takes its interrupt controller from the AA-064 description or boots from ACPI tables on aarch64, a stack-depth result for a whole kernel image beyond what the composition's own build step reports (`tessera/build/tarwin-kernel/build-kernel.sh`, `STACK`), a debug image that drives the AA-066 kernel debug support from its stub, kernel debug on physical CPUs (`KernelDebugProbe` runs one QEMU CPU and `KernelDebugSMPProbe` two) |
        | tarwin-mm | Physical page arenas, type-isolated small-object slabs with quarantine, mapping restrictions, A.2 regions, zero/copy/tag restoration, LZ4 blocks, file-cache leases, footprint, purge and jetsam selection | Swift runtime heap entry points, MTE heap, live page faults, a running reclamation thread, TRFS backing, swap or zstd compaction |
        | tarwin-time | Monotonic/boot/UTC shared page, bounded slews, absolute deadline conversion, watchdog thresholds | Every-process LibTessera integration, live power transitions or NMI lockup detection |
        """#)

        DocText("Integration constraints").docHeading(2).tocID("integration-constraints")

        DocMarkdown(#"""
        1. A caller of `chooseSlot` must durably write the returned active slot and remaining attempts before entry when `persist` is true. All paths, including recovery, must authenticate and apply the monotonic floor. A candidate version alone cannot advance it.
        2. Validate the aligned block's extent and fields before emitting bytes. Decode into private storage, accept only on completion, then validate the train and external physical references against the immutable memory map. Secure Boot and other state bits describe the handoff, not evidence of its origin.
        3. `makeArena` consumes eligibility bits only from usable RAM after all permanent and temporary reservations. `takePages` returns physical ownership, not initialized user memory. No page is publishable without initialization and the gated page-table writer.
           A monitored arena counts corrected errors per physical page and excludes
           a retired page even after the enclosing buddy allocation is released.
           Fatal reports require trusted reverse mappings: a user-only frame requires
           termination of all affected processes, while kernel or unknown use requires
           panic. These are dispositions, not evidence of live teardown or recovery.
        4. Descriptors have no privileged side effect. Only the authorized writer may install them and must perform architecture-specific synchronization and invalidation. Unsupported translation formats fail closed.
        5. TRFS implements the `FilePager` lease on its unified file-cache frame. Pin through installation; release only after teardown and invalidation. These leases do not authorize executable mappings. Anonymous reclaim stores raw LZ4 blocks including packed allocation tags; do not evict on failure or unless storing the block saves memory. Restore into an unpublished frame and discard partial output on any error.
        6. [Boot kernel preflight](../../tessera/build/tarwin/Sources/TarbootPreflight/KernelMember.swift) validates the TIRA directory, verifies the selected raw member’s BLAKE3-256 digest, and passes just that member to the loader’s ELF64 preflight. ELF note offsets are member-relative and valid only on the same pinned bytes. Neither the digest nor a signature note authenticates the archive; boot-set certificate verification, note policy, anti-rollback and verified mapping remain mandatory. Zstd members are reported as compressed, not inspected or accepted.
        """#)

        DocText("Firmware and TPM interop").docHeading(2).tocID("firmware-and-tpm-interop")

        DocMarkdown(#"""
        The TPM test sends a Swift-encoded PCR_Extend command to a fresh software TPM and checks PCR 8 against SHA-256 replay of its Event2 digest. The device-tree tests consume QEMU-generated trees. A separate [firmware probe](../tarboot/tests/FirmwareProbe/README.md) exercises UEFI exit, a real reserved physical page, and the [bootstrap run queue and clock binding](../../tessera/build/tarwin/Sources/TarwinBootstrap/BootCPU.swift) in all three QEMU guests. Dispatch uses test clock samples; there is no timer interrupt or context switch. The probe is not a signed Tarwin boot set or a kernel.

        The separate fixed, non-restorable AArch64 debug profile uses an independently
        provisioned EFI verifier, two pinned enrollments and a fresh swtpm. The
        firmware binds the frozen archive and configuration to live PCRs 8/9 before
        installing any kernel. The original signed four-member fixture subsequently
        entered its intake kernel, which independently reverified the boot set and
        measured init into PCR 10. This did not run init, mount a signed system root
        or prove production trust. Changing the retained archive or swapping the
        detached PIO signature stopped the firmware before kernel installation.
        """#)

        DocText("Clock and memory diagnostics").docHeading(2).tocID("clock-and-memory-diagnostics")

        DocMarkdown(#"""
        The AArch64 W1 private-image builder requires a kernel-owned coherent time
        frame. Its first A.2 shared-region page is RO/NX in each unpublished root.
        For UTC the clock service can schedule one insertion or deletion window in
        Boot time. The 24-hour smear and ordinary discipline share the 500 ppm
        budget, including during sleep; UTC timers invert the same interpolation.
        This is a kernel clock primitive, not a source of authenticated leap notices.
        The VHE clock probe uses that mapping code, not a signed launch. For the
        per-CPU comparator, run `bash tests/ArmDeadlineProbe/run.sh` and
        `bash tests/RvDeadlineProbe/run.sh` from `tarwin-time` with
        `EMBEDDED_SWIFTC` set. Each services a real timer interrupt in the boot
        queue and disarms for single-context or idle dispatch; neither switches a
        live thread stack. Both guests also deliver two coalesced one-shots in one
        IRQ, wake a parked scheduler context and disarm the comparator. In the
        single-hart rv64 diagnostic a Goldfish RTC alarm wakes WFI through PLIC;
        a non-wake timer does not program that alarm and is delivered after resume.
        This is not device/system suspend. RV64 also refuses a profile without Sstc.
        Set `AIA_RTC=1` for the single-hart supervisor APLIC/IMSIC profile.
        The guest checks its firmware tree before any timer or controller access:
        RTC source 11 must route through the S-mode domain to hart 0's supervisor
        interrupt file. Both absent Ssaia and a machine-domain parent are refused. After a WFI
        wake it exercises the device package's port binding: mask on interrupt, refuse
        rearm while the one-slot port is full or for the wrong epoch, then deliver
        the pending level on rearm. Both port packets identify vector 65. This uses
        an exclusive cold domain and kernel-local port; it is not generic controller
        discovery, a userspace driver or an end-to-end Interrupt.complete syscall.
        With two harts, OpenSBI starts the other enumerated hart on a private stack;
        two bounded counter rendezvous and a peer read of the published time page
        are followed by an observed HSM stop. The frequency check brackets reads of
        the Goldfish RTC and refuses a doubled DT timebase. Both devices use QEMU
        virtual time, not independent physical oscillators. No thread migrates.
        The separate EL2 `tests/ArmClockSMPProbe/run.sh` fixture starts the
        firmware-enumerated secondary with PSCI CPU_ON, checks both CNTFRQ values
        and CNTVCT against PL031 and two bounded rendezvous, reads the shared
        page on that CPU, then observes AFFINITY_INFO return OFF after CPU_OFF.
        A non-PSCI secondary is refused before CPU_ON. Both stacks are private;
        this fixture is not a production secondary security setup or EL0 launch.
        The x64 firmware probe (`TARBOOT_TEST_CPU=1 TARBOOT_TEST_TSC_REFUSAL=1`)
        refuses QEMU TCG's unsupported CPU; positive x2APIC/TSC-deadline delivery
        needs a capable machine. No periodic fallback is enabled.

        With `ARM_WATCHDOG=1` the Arm deadline runner instead checks the single-CPU
        SBSA watchdog. The guest validates both frames in its DT before any watchdog
        MMIO. Nine distinct boot-queue dispatches feed the emulated device; a replay
        does not. After dispatch stops, QEMU asserts WS0 and WS1, resets, and the
        same guest boots again. Overlapping or absent frames produce no accesses.
        This is not a production SMP health policy, NMI panic or physical reset test.

        All three QEMU firmware diagnostics also build and read back a physical TBIB
        with a RAW firmware seed, validated RSDP/XSDT or FDT, the randomized test
        reservation, and the ESP archive. Its map tags exactly the loader's archive
        and handoff reservations. Readback validates their extents, not kernel entry.

        The [stage-0 W0 build](../../tessera/build/tarwin-stage0/README.md) uses Apple's
        Embedded Swift compiler on macOS and A12's native image writer. It produces
        a separate unsigned aarch64 kernel candidate for the signing pipeline.
        The [KLF Swift preflight](../../tessera/build/tarwin-profile/README.md) applies to
        the later self-hosted compiler transition and is not a stage-0 prerequisite.

        Compiler object checks do not verify generic specializations for unknown future callers, kernel-profile Embedded Swift code generation, interrupt/stack discipline or a linked kernel. Release boot, a signed userspace entry, live page faults, signed execution on all three ISAs, reference hardware, canonical TRFS and same-device performance comparisons remain unverified.
        """#)
    }
}
