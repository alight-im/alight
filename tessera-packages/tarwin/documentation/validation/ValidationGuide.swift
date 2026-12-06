import DocKit

/// Operator guide for repeating Tarwin boot, hosted user-mode, macOS integration, conformance and release-packaging validation without mistaking one evidence class for another.
///
/// Converted from `tessera-packages/tarwin/docs/validation.md`. The markdown original remains
/// canonical until the DocKit pipeline renders this tree end-to-end;
/// do not delete it yet.
@DocPage(title: "Tarwin validation, boot and hosted operation", path: "tarwin/validation")
enum ValidationGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        This guide is the operational companion to coverage.md. It explains how to repeat the implemented validation surfaces and how to read their results. It does not relax the release bar: Tarwin remains blocked until the reference-ISA conformance suites and performance gates are accepted.
        """#)

        DocText(#"""
        All commands below are relative to `tessera-packages/tarwin` unless they say otherwise. On a shared build machine, invoke every ad hoc Swift compile, build or test through the machine-wide queue, for example:
        """#)

        DocCode(#"""
        swiftq run swift test --package-path conformance --filter AcceptanceTests
        """#, language: "sh")

        DocText(#"""
        Do not bypass the queue with direct `swift build` or `swift test` invocations. The root harnesses and conformance scripts either submit their Swift work to `swiftq` themselves or report missing harness evidence when the queue is not available. `TARWIN_SWIFTQ` names a nonstandard queue command.
        """#)

        DocText("1. Evidence classes").docHeading(1).tocID("1-evidence-classes")

        DocText(#"""
        Table columns: Evidence — What it proves — What it never proves by itself.
        """#)

        DocText(#"""
        Evidence: Portable host tests; What it proves: Production logic, wire formats, state machines and package composition on the host; What it never proves by itself: That a Tarwin kernel booted, that firmware accepted it, or native conformance
        """#)

        DocText(#"""
        Evidence: Embedded compile/profile gates; What it proves: The selected modules compile as freestanding Embedded Swift with the kernel profile restrictions; What it never proves by itself: That the complete kernel links, enters or runs correctly
        """#)

        DocText(#"""
        Evidence: QEMU boundary boots and scenarios; What it proves: Real machine-code behavior as far as the tree's recorded implementation boundary; What it never proves by itself: Behavior beyond that boundary, physical-hardware acceptance or performance
        """#)

        DocText(#"""
        Evidence: QEMU conformance guests; What it proves: The cases the guest actually executes on the emulator machines; What it never proves by itself: Acceptance of every section 34 suite, physical-hardware behavior or host-independent performance
        """#)

        DocText(#"""
        Evidence: Hosted user-mode macOS runs; What it proves: The production Tarwind composition and hosted providers running as macOS user-mode code; What it never proves by itself: Native kernel acceptance, a complete Tessera.app userland, or a substitute for reference-ISA results
        """#)

        DocText(#"""
        Evidence: Firmware, qtest and Metal integration; What it proves: Interoperation with the named host/firmware/Metal surface; What it never proves by itself: Unrelated firmware, physical scanout or end-to-end user-mode application acceptance
        """#)

        DocText(#"""
        Evidence: Release-package validation; What it proves: That artifacts authenticate and satisfy their distribution layout contract; What it never proves by itself: That the contained train boots everywhere or that release acceptance is complete
        """#)

        DocText(#"""
        A successful development row is not a requirement completed unless coverage.md records it as satisfying that requirement. A host without a probe's emulator, firmware image, debugger, TPM simulator or other machine-local equipment produces missing evidence (`not run` or `no-verdict`), never a pass.
        """#)

        DocText(#"""
        Continuous-integration object-cache reuse is same-input evidence only inside the workflow's build semantics. The CI matrix fingerprints the normative `Build`, `Test` and `Build release products` steps into a distinct `workflowCacheKey` and carries that component through the primary, restore, generation-probe and save keys of both package and release-product matrices. A package-generation fallback may widen across package generations, but never across objects compiled under different validation flags or commands; edits outside those normative steps do not by themselves cold-build every package. This cache discipline is evidence hygiene, not an additional validation verdict.
        """#)

        DocText("2. The two root harnesses").docHeading(1).tocID("2-the-two-root-harnesses")

        DocText("2.1 Section 6 boot matrix").docHeading(2).tocID("2-1-section-6-boot-matrix")

        DocText(#"""
        `boot-tests.sh` is the section 6 validation matrix. It snapshots one tree and runs the bootless artifact checks, boundary boots, boot-configuration and handoff scenarios, slot scenarios, soft-reboot and recovery probes and CPU bring-up probes selected by its arguments.
        """#)

        DocCode(#"""
        bash boot-tests.sh --print-plan
        bash boot-tests.sh --print-plan --only=handoff x64
        bash boot-tests.sh --only=composition aarch64
        bash boot-tests.sh aarch64 x64 rv64
        bash boot-tests.sh --keep --only=boot-chain x64
        """#, language: "sh")

        DocText(#"""
        Valid areas are `composition`, `boot-chain`, `boot-config`, `handoff`, `slots`, `soft-reboot`, `recovery` and `cpu-bringup`. `--only` takes a comma-separated list. With no architecture or area, the whole matrix is selected for aarch64, x64 and rv64.
        """#)

        DocText(#"""
        The report is `<work>/section6-validation.tsv`. Each row is one of:
        """#)

        DocText(#"""
        - `passed` — the runnable owner suite passed;
        """#)

        DocText(#"""
        - `failed` — the runnable owner suite contradicted the implementation;
        """#)

        DocText(#"""
        - `no-verdict` — tools, firmware or the tree prevented a verdict;
        """#)

        DocText(#"""
        - `implementation-boundary` — the row names an exact place the tree cannot yet build or boot that validation.
        """#)

        DocText(#"""
        The command exits 1 when runnable evidence contradicts the implementation, 2 when harness equipment or the tree prevented a verdict and 0 when every runnable validation passed with the boundaries still exact. Boundary rows are not skips: the validator checks source-level capability evidence before recording one, and a row whose capability has appeared fails as stale until the scenario and matrix are updated in the same change.
        """#)

        DocText(#"""
        By default the work directory is temporary and removed. `--keep` preserves it and prints its path; `TARWIN_BOOT_TESTS_WORK` names the work directory outright and is always preserved. The end-to-end harness environment remains in force, including `TARWIN_E2E_TOOLS` for a reusable tool cache, `TARWIN_E2E_SECONDS` for one boot, `TARWIN_E2E_UEFI_SECONDS` for a tarboot UEFI boot, `TARWIN_E2E_KERNEL_SECONDS` for a composed-kernel stage wait and `TARWIN_E2E_LOCKUP_SECONDS` for the hard-lockup probe. `TARWIN_HOST_SUITE_TIMEOUT_SECONDS` is the host-suite runner's outer bound for long compile-and-boot entries.
        """#)

        DocText(#"""
        The detailed ladder, probe meanings and scenario commands are owned by ../conformance/e2e/README.md. The recorded boot endpoints are in ../conformance/e2e/boundaries.tsv. Treat that ledger as the current boot boundary rather than copying it into other documentation. It is generated by `run.sh --record`; never edit it by hand.
        """#)

        DocText("2.2 Platform integration gate").docHeading(2).tocID("2-2-platform-integration-gate")

        DocText(#"""
        `platform-tests.sh` is the tree-wide integration gate. It combines:
        """#)

        DocText(#"""
        - freestanding compile and kernel-profile gates for the three kernel targets;
        """#)

        DocText(#"""
        - architecture, memory, scheduler, object, IPC, syscall, security, loader, device, block, network, GPU, power, TRFS and update compile gates;
        """#)

        DocText(#"""
        - QEMU execution probes, boot-chain composition rows, firmware interop and transfer probes;
        """#)

        DocText(#"""
        - host unit/integration suites for boot composition, packaging, drivers, conformance preparation and update/recovery machinery;
        """#)

        DocText(#"""
        - on macOS, the hosted user-mode Tarwind, task, LibTessera, package, Metal, IOKit/HID/audio/power and hosted conformance integration described below.
        """#)

        DocText(#"""
        Run it as:
        """#)

        DocCode(#"""
        sh platform-tests.sh
        """#, language: "sh")

        DocText(#"""
        A full run is the default and is the only form that can be read as the root integration gate. For scoped integration evidence, `TARWIN_GATE_SELECT` takes a comma-separated list of case-insensitive substrings matched against each gate's recorded name: the script path for script gates and `swift suite <package path>` for host suites. For example:
        """#)

        DocCode(#"""
        TARWIN_GATE_SELECT=boot-tests sh platform-tests.sh
        TARWIN_GATE_SELECT='tarwin-arch-rv64,packaging' sh platform-tests.sh
        """#, language: "sh")

        DocText(#"""
        Whitespace at the edges of a selector is list formatting; spaces inside the selector are significant because gate names themselves contain spaces. The list is normalized once and the verdict is applied before expensive equipment, compiler or toolchain probes, including composite probe groups: a deselected gate is neither executed nor treated as missing equipment and is recorded separately in the closing count as deselected by the operator. A scoped green run therefore remains visibly scoped and never reads as a full run. A selection that reaches no gate at all is vacuous harness input, not success: the summary names it and the script exits nonzero. Selection does not turn a failure, skip or deselection into a pass.
        """#)

        DocText(#"""
        This is an integration gate, not the normal inner loop for a one-package change. While iterating, run the narrow test filter for the behavior changed; use the root gate, scoped when appropriate, when integration evidence is required or when nothing else remains unblocked. The script detects machine-local equipment itself. Missing QEMU, `timeout`, Embedded Swift target support, LLVM object tools, firmware, LLDB, `swtpm`, Metal or the compile queue is reported as missing harness evidence for that probe rather than as proof of success or failure.
        """#)

        DocText(#"""
        The gate's verdicts are independent evidence. It deliberately does not fail fast: every executed script, compile gate and Swift suite is recorded once, a failure is recorded against that gate, and the remaining gates still run. At the end the script either reports that no executed gate failed or lists every recorded failure and exits nonzero. This means one broken package does not suppress the boot matrix, hosted user-mode or macOS integration evidence behind it. The accounting itself fails closed: if the gate's own recording breaks, the run is a failure rather than evidence, and each hosted conformance row is recorded exactly once because the duplicated loop was dropped from the Darwin gate. Machine-local `not run` diagnostics are still missing evidence, not failures; the boot matrix's exit status 2 keeps that distinction rather than being folded into a boot contradiction. A host Swift suite whose command exits green must still produce non-skipped execution evidence in its XCTest log or xUnit output; a green build with no executed non-skipped test case is recorded as that suite's failure, never as a pass.
        """#)

        DocText(#"""
        Two wiring rows are easy to misread. The lifecycle gate compiles `TarwinTaskLifecycle` with the launch, memory, security, scheduling, IPC and syscall kernel modules it joins as allocation-free Embedded Swift for all three kernel targets; it is compile evidence, not a linked kernel or boot. The rv64 compile-queue gate uses fake toolchain commands to prove the shared probe shims queue direct compile-pipeline admissions, reuse the selected tool in build children, avoid nested admission inside an already queued gate and fail closed when `swiftq` is absent. It runs no real compiler and is therefore queue-boundary evidence only. Separately, the x64 package conformance gates route their real Swift, assembler and linker invocations through the machine-wide compile queue and resolve standard tools away from harness queue shims so admission does not nest; their compile verdicts are real x64 gate evidence, while the queue redirection itself is harness wiring rather than a new machine contract. The memory-kernel embedded gate now compiles `TarwinMMVirt` in dependency order before the profile-held `TarwinMemoryKernel`, and the IPC kernel gate both compiles `TarwinIPCKernel` and its joined kernel modules allocation-free for the three targets and holds `TarwinIPCKernel` itself to the section 8.1 kernel profile. Those rows remain compile/profile evidence only: neither links nor boots a kernel.
        """#)

        DocText(#"""
        On macOS the gate also executes `conformance/check-hosted-kernel-conformance.sh` and `conformance/check-hosted-kernel-extended-conformance.sh` after the hosted conformance package suites. Each driver builds the real `tarwin-hosted-conformance` product through the compile queue, boots one fresh production `TarwinArchHostedMachine` for every case in its registry population and validates the driver-owned evidence envelope of every boot. The core script carries the bounded cross-suite population; the extended script carries the more expensive device, power, probe, deep-limit and trace population. Both share `hosted-kernel-conformance-common.sh`, so index, capture, binding and pass-row rules cannot drift apart. The scripts and host-suite registry own the changing case lists; this guide deliberately does not freeze a count. They are stronger hosted wiring evidence than the package tests alone, but remain `tarwin-hosted` development evidence rather than reference-ISA acceptance.
        """#)

        DocText(#"""
        The gate wires several architecture boundaries individually rather than through a package-local aggregate. Its user-mode probe inventory includes the aarch64 virtual-counter grant, rv64 Zicbom cache-block maintenance and Sstc/scounteren timer-counter paths, x64 APX extended context state and x64 supervisor/user control-flow state. Each probe has its own explicit absence or `NOT RUN` marker for a processor or emulator without the required feature; that marker is missing evidence, not a pass. The UEFI transfer probe inventory covers aarch64, x64 and rv64. x64 uses a host processor through KVM where the host offers it, and rv64 needs Secure-Boot-enforcing firmware rather than the stock firmware QEMU ships.
        """#)

        DocText(#"""
        Embedded execution probes that derive their compiler bin from `EMBEDDED_SWIFTC` are provisioned by the gate itself when it can resolve an Embedded-capable toolchain: in compile-queue mode the bin contains queue shims for the compiler, Clang, linker and LLVM object tools; otherwise it contains ordinary shims to the resolved tools. The aarch64/x64/rv64 deadline, clock and virtualization-header probes therefore stand under their own equipment verdicts rather than inside the W1 composition row. This does not relax W1 itself: the composition builds through SwiftPM's `--toolchain` layout and still genuinely requires an operator-named swift.org toolchain in `EMBEDDED_SWIFTC`.
        """#)

        DocText(#"""
        The section 28.3 counter probes are wired into both the root gate and the host-suite registry. The x64 probe at `tarwin-trace/counters/tests/X64CounterProbe/run.sh` runs in `platform-tests.sh` on QEMU's q35 machine beside the aarch64 and rv64 probes, and can also run directly or through `tarwin-host-suites` as `probe.trace.x64-counters`. A QEMU CPU model without architectural performance monitoring makes the probe print `x64 counters: NOT RUN` and exit zero; the root gate's common probe accounting records that whole-probe marker as missing harness evidence, never as a passed counter verdict. Partial optional-feature `NOT RUN` lines after positive evidence do not erase the evidence the probe did produce.
        """#)

        DocText(#"""
        The x64 ACPI system-reset probe at `tarwin-arch-x64/tests/SystemResetProbe/run.sh` is wired into `platform-tests.sh` beside the aarch64 PSCI and rv64 SBI reset probes. It discovers checksum-valid RSDP, root-table and FADT firmware evidence, proves wrong-space refusal before touching the machine, scans the linked probe for retained vector or x87 register use, prints its marker immediately before the validated terminal reset write and treats QEMU's clean `-no-reboot` exit after that marker as the positive machine evidence. Its `NOT RUN` output is missing equipment or firmware evidence, never a pass. A root-gate run can therefore produce an x64 system-reset verdict. The probe is not currently in the host-suite registry, so a `tarwin-host-suites` run does not name it; that absence does not subtract from the root-gate evidence and is not itself machine evidence. If either wiring fact changes, the harness and this guide must move in the same request.
        """#)

        DocText(#"""
        The aarch64 instruction-meter probe at `tarwin-arch-aarch64/tests/InstructionMeterProbe/run.sh` is wired into the root gate beside the aarch64 user-counter grant. It requires QEMU's precise icount mode because adaptive icount does not implement the architected instruction-retirement event; a CPU model without a spare architected counter is explicit missing evidence. Its pass means discovery, exact kernel-only programming, kernel counting, user-mode exclusion and the stopped-counter guarantee executed on QEMU, not physical-processor acceptance.
        """#)

        DocText(#"""
        The aarch64 generic-watchdog probe at `tarwin-arch-aarch64/tests/GenericWatchdogProbe/run.sh` executes the production SBSA watchdog driver on QEMU's emulated `sbsa-gwdt`. Its positive verdict means exact identification and quiescent initial state, revision-one timeout programming, enable readback, one refresh for one new dispatch, first-stage timeout evidence and refusal to service after that warning. It is watchdog device-model evidence, not physical watchdog or platform-reset acceptance. Missing QEMU is missing harness evidence; a QEMU or probe failure is a failed probe, not a pass.
        """#)

        DocText(#"""
        The aarch64 hardware dirty-state probe at `tarwin-arch-aarch64/tests/HardwareDirtyProbe/run.sh` is wired into the same root gate. On QEMU `-cpu max` it runs the production translation code and requires the machine's FEAT_HAFDBS evidence: TCR_EL2 has both HA and HD programmed, a read through a clean dirty-tracked user leaf leaves the leaf clean, the first write completes while the page-table walker publishes the exact dirty DBM encoding, and software can consume, invalidate, re-arm and observe a second write. A positive verdict is QEMU walker evidence for the production dirty-state contract, not physical-hardware acceptance; missing QEMU or missing feature evidence is not a pass.
        """#)

        DocText(#"""
        `tarwin-arch-rv64/tests/check-conformance.sh` is intentionally not invoked by the root gate: it is the package-local parallel aggregate of the rv64 compile, assembly-link, kernel-profile, stack-depth and bare-metal probes already wired individually, so invoking it would repeat the same machines without adding a verdict. Run it directly only when iterating inside that package. On macOS the root gate probes the `../devicekit` and `../libtessera/app/Backend/Tarwin` manifests before admitting the NativeDriverKit, rtc, usb and KMetal address/fence hosted driver-conformance suites. While either manifest lacks the macOS 26 floor, those rows are explicit missing evidence. Once both manifests carry the floor, the suites enter the gate automatically and their compile and test verdicts count as ordinary hosted evidence. Do not treat a floor-caused missing row as a Tarwin conformance failure or silence it as a pass.
        """#)

        DocText(#"""
        Important harness variables are:
        """#)

        DocText(#"""
        Table columns: Variable — Meaning.
        """#)

        DocText(#"""
        `EMBEDDED_SWIFTC` — Compiler used for Embedded Swift freestanding targets when the default `swiftc` is not the intended one; required explicitly for the W1 SwiftPM `--toolchain` composition, while ordinary embedded execution probes receive a harness-provisioned value when the resolved default toolchain is sufficient
        """#)

        DocText(#"""
        `TARWIN_SWIFTQ` — Queue command when it is not `swiftq` on `PATH`
        """#)

        DocText(#"""
        `TARWIN_GATE_SELECT` — Optional comma-separated case-insensitive substrings selecting root integration gates by recorded name; deselected gates are reported separately, and a selection reaching no gate fails as vacuous
        """#)

        DocText(#"""
        `QEMU_FIRMWARE` — QEMU firmware data directory; the harness derives per-ISA EDK II image paths from its layout
        """#)

        DocText(#"""
        `EDK2_CODE`, `EDK2_VARS` — Explicit EDK II code/variable-store images when `QEMU_FIRMWARE` does not supply the pair
        """#)

        DocText(#"""
        `SECURE_FIRMWARE_RV64`, `SECURE_FIRMWARE_RV64_VARS` — Secure-Boot-capable rv64 firmware and variable-store template, which QEMU's stock rv64 firmware does not provide
        """#)

        DocText(#"""
        `TARWIN_LLDB` — Debugger used by the stop-guest harness when the toolchain's LLDB is not the intended one
        """#)

        DocText(#"""
        `OPENSSL` — OpenSSL 3.5 or newer with Ed25519 and ML-DSA-65 for the hosted debug signer when normal discovery does not select it
        """#)

        DocText(#"""
        For x64 scenarios that require host-processor behavior, KVM is used where the host offers it; QEMU's invented x64 processors are not evidence of the required processor feature set. The script's own comments are the detailed inventory of which probe needs which tool.
        """#)

        DocText("3. Boot-chain interpretation").docHeading(1).tocID("3-boot-chain-interpretation")

        DocText(#"""
        The section 6 matrix separates five questions that are often conflated:
        """#)

        DocText(#"""
        1. Artifact composition. `composition` rows ask whether the direct kernel artifacts and signed W0 boot-set members can be produced without booting.
        """#)

        DocText(#"""
        2. Firmware and tarboot behavior. `boot-chain`, `boot-config`, `handoff` and `slots` rows validate the chain through tarboot's production rules and test kernels.
        """#)

        DocText(#"""
        3. Composed-kernel progress. `staged-kernel` and the tarboot chain rows in `boundaries.tsv` record how far the real composed kernel continues after entry.
        """#)

        DocText(#"""
        4. Restart and maintenance behavior. `soft-reboot`, `recovery` and the panic/observe/guard/shootdown/lockup probes check transitions after a reset or a deliberate fault.
        """#)

        DocText(#"""
        5. Processor publication. `cpu-bringup` rows check architecture-specific secondary-processor entry evidence.
        """#)

        DocText(#"""
        A tarboot test-kernel success does not imply that the composed kernel reaches the same point. Conversely, a composed-kernel boundary does not invalidate a passed handoff, configuration or slot scenario: those scenarios deliberately exercise the chain with tarboot's boot-path test kernel. Read the chain and configuration columns together.
        """#)

        DocText(#"""
        The bootless boundary checks also leave machine-readable verdict evidence: `composition-validation.tsv` for direct-kernel artifact composition and `w0-validation.tsv` for signed-W0 production. Each row names the architecture, configuration, verdict and recorded-boundary detail; the host-suite runner preserves the files beside the entry log. A missing or unwritable report is missing evidence, never a pass, and a stale row means the corresponding QEMU boot must establish and record the moved boundary in the same implementation change.
        """#)

        DocText(#"""
        The current UEFI recovery rows are explicit implementation boundaries: the recovery boot-set probe has only the raw-payload chain, and the x64 recovery chain also requires the recovery kernel's x64 entry. The matrix is designed to fail when those facts stop being true, so the implementation and matrix must move in one change.
        """#)

        DocText("4. Hosted user-mode Tarwin on macOS").docHeading(1).tocID("4-hosted-user-mode-tarwin-on-macos")

        DocText("4.1 What exists now").docHeading(2).tocID("4-1-what-exists-now")

        DocText(#"""
        The hosted implementation is real, but its scope is exact:
        """#)

        DocText(#"""
        - `tarwin-arch-hosted` provides the macOS hosted platform layer. The package is regular Swift for Apple silicon macOS with a macOS 26 deployment floor, without making the other Tarwin layers import Darwin. It implements XNU work intervals over the host's workloop primitives, with host benchmarks beside the hosted tests; this is user-mode scheduler-hint evidence, not native scheduler acceptance. Its hosted event queue also implements manual user completion edges: macOS uses `EVFILT_USER`, Linux uses an eventfd, signals coalesce without carrying a message, delivery resets the edge and cancellation or a non-user token is refused. Its Mach receive path reserves the format-zero security trailer even when no audit trailer is requested, so an empty message fits exactly instead of failing as too large.
        """#)

        DocText(#"""
        - `HostProcess` is the exact child-process launch primitive beneath hosted tasks. It spawns with no inherited file descriptors, an empty environment and clean signal state, starts suspended by default, requires a bootstrap send right rather than exposing the parent's ambient bootstrap namespace, can install a borrowed task-exception send right in the same spawn in the `EXCEPTION_DEFAULT` plus `MACH_EXCEPTION_CODES`/`ARM_THREAD_STATE64` form `HostExceptionPort` serves (so the first user instruction cannot fault before its handler exists), is meant to have its exit edge registered before user code resumes, reaps nonblocking and caches exact exit-or-signal status once, refuses recycled process-number evidence and destroys an unreaped child by killing and reaping it. The launch benchmark compares ordinary and exception-port launch cost beside unrelated live processes. This is process-supervision evidence only; it is not yet the complete verified guest application launch path.
        """#)

        DocText(#"""
        - `tessera/build/tarwin-hosted` composes Tarwind, the hosted kernel, as a regular Swift macOS process. It boots time, objects, syscalls, storage, networking, scheduler integration and diagnostics; it opens or creates a sparse TRFS data disk, verifies and mounts a supplied read-only system volume, exposes serialized TRFS operations, implements scoped network policy and socket readiness, and keeps kernel-object state behind the kernel lock.
        """#)

        DocText(#"""
        - `tarwin-task` implements the versioned Mach command/check-in protocol and the sandboxed task executable. One task reserves the 64 GiB task window, receives memory-entry and thread commands and clears its bootstrap port before serving commands.
        """#)

        DocText(#"""
        - `TarwinHostedImage` and the syscall hosted packages implement pieces of the image trap rewrite/enrollment and gate decode machinery needed for a verified Tarwin image to enter the hosted gate.
        """#)

        DocText(#"""
        - `tarwin-hosted-sign` signs hosted debug-application-only AArch64 images with the pinned development trust fixture. Those keys never authorize system images or production applications.
        """#)

        DocText(#"""
        - Hosted conformance has two distinct surfaces. `conformance/tarwind-hosted` boots the real composed Tarwind/task stack for object, IPC, syscall, synchronization, storage, network-policy, crash and scheduling-mapping integration checks. `tarwin-arch-hosted/conformance` is the section 34.1 hosted execution runner: every registered case boots a fresh `TarwinArchHostedMachine`, drives production kernel packages on hosted virtual CPUs and writes captures using the acceptance outcome vocabulary under a `tarwin-hosted` system identity that cannot be misread as native acceptance. Its recurring cross-suite population is owned by the runner registry rather than this guide and currently spans object enforcement, IPC, syscall dispatch/user-copy isolation, scheduling and time behavior, memory, allocator, loader, security, boot/update behavior and exact CPU limits. A separate extended population covers device, power, probe, deep-limit and trace behavior. The host-suite registry has end-to-end `integration.hosted-kernel-conformance` and `integration.hosted-kernel-extended-conformance` rows: each builds the real runner through the compile queue, executes its population with one fresh hosted kernel composition per case, and publishes a strict index plus one capture per key. The root integration gate invokes both drivers as well as the conformance package tests. Those captures remain hosted development evidence.
        """#)

        DocText(#"""
        - The hosted I/O preflight builds the real sandboxed `tarwin-task`, boots Tarwind over a fresh disposable data disk and a generated read-only TRFS fixture, checks ordered boot/measurement witnesses, receives the task check-in, terminates and reaps the child, requires a concurrent boot of the same data image to be refused while the first kernel holds it and a concurrent boot of an independent data image to succeed. That pair proves image-scoped media exclusion rather than a one-kernel-per-process limit. The preflight then writes one authenticated data file, shuts down, remounts and reads it back, and finally damages both data-volume anchors and proves the next boot refuses the volume without reformatting or rewriting it.
        """#)

        DocText(#"""
        - macOS driver packages exercise host Metal, HID, audio, power and display services. Hosted Metal validation reads pixels back from the real Metal queue.
        """#)

        DocText(#"""
        - The hosted macOS power host owns proactive IOKit assertions centrally in `MacPowerHost.assertions`. While hosted-machine policy requires continuity it may prevent automatic user-idle system sleep, and while scanout is active it may prevent user-idle display dimming. These assertions do not prevent lid close, explicit user sleep, low-battery sleep or thermal sleep, and independent components must not take competing assertions around the central power owner. Acquisition and release are exact and idempotent: creation failure leaves no assertion, release failure keeps the identifier tracked for retry, and `stop()` releases every owned assertion. This is host power-policy integration evidence, not physical battery or thermal endurance evidence.
        """#)

        DocText(#"""
        These are user-mode integration facts. They do not mean a full Tessera.app or a signed guest application userland is finished.
        """#)

        DocText("4.2 What is not yet established").docHeading(2).tocID("4-2-what-is-not-yet-established")

        DocText(#"""
        The following must not be claimed from the existing evidence:
        """#)

        DocText(#"""
        - a user-facing Tessera.app boot of the desktop;
        """#)

        DocText(#"""
        - an end-to-end signed guest application exchanging file and network I/O;
        """#)

        DocText(#"""
        - guest-visible file/node/network system-call providers wired through a real application process;
        """#)

        DocText(#"""
        - verified launch, guest memory transport and normal exit as one production path;
        """#)

        DocText(#"""
        - graphics through a running MosaicDisplay userland;
        """#)

        DocText(#"""
        - native aarch64/x64/rv64 acceptance or any performance gate.
        """#)

        DocText(#"""
        `conformance/hosted-e2e` keeps its full application run unavailable until those pieces exist. A successful preflight, signer test, SDK source file or in-kernel diagnostic gate call is not guest I/O. The normative product shape is ../../tessera/roadmap/TarwinHosted.md; where that roadmap describes unfinished end state, the implementation documents named above determine the current state.
        """#)

        DocText(#"""
        One macOS-specific task-host fact is already pinned: on macOS 26.6.2 the probe could write `TPIDR_EL0` but the value did not survive a blocking `nanosleep`. Hosted TLS therefore uses the gate-page TCB access path rather than relying on `TPIDR_EL0` preservation.
        """#)

        DocText("4.3 Repeating the hosted evidence").docHeading(2).tocID("4-3-repeating-the-hosted-evidence")

        DocText(#"""
        Use Apple silicon macOS 26 or later, a current Swift toolchain and `swiftq`. From `tessera-packages/tarwin`, the principal targeted entry points are:
        """#)

        DocCode(#"""
        swiftq run swift test --package-path ../tessera/build/tarwin-hosted \
          --filter TarwindKernelTests
        swiftq run swift test --package-path conformance/tarwind-hosted \
          --filter HostedConformanceTests
        swiftq run swift test --package-path tarwin-arch-hosted/conformance \
          --filter SuiteExecutionTests
        swiftq run swift run --package-path tarwin-arch-hosted/conformance \
          tarwin-hosted-conformance --list
        sh conformance/check-hosted-kernel-conformance.sh
        sh conformance/hosted-e2e/check.sh
        swiftq run swift test --package-path tarwin-arch-hosted \
          --filter <changed-suite>
        swiftq run swift test --package-path tarwin-task \
          --filter TaskCommandTests
        """#, language: "sh")

        DocText(#"""
        The `tarwin-arch-hosted/conformance` test command is the same package gate the root integration gate runs. The `--list` command is wiring inspection, not execution. To produce captures for a selected hosted suite, give the runner a new output directory and suite or case selector, for example `tarwin-hosted-conformance --output <new-output-dir> --suite loader`; a manual capture remains hosted evidence even when every row passes.
        """#)

        DocText(#"""
        `conformance/hosted-e2e/check.sh` queues its own Swift builds and tests. It must pass exactly as written; weakening its missing-system or damaged-system anchor refusals, its same-image lock refusal and independent-image success pair, or its damaged-data-volume no-reformat proof, is not a valid way to make it pass. Use the root `platform-tests.sh` Darwin gate for the complete hosted integration sweep, including the hosted package loop, kernel-ports/conformance suites, the hosted kernel conformance driver, fuzz and scale host evidence, macOS driver packages and Metal validation.
        """#)

        DocText(#"""
        Hosted evidence is development evidence. It may expose races and integration failures early because it runs the same production packages, but it never counts as the native reference-ISA acceptance required for release.
        """#)

        DocText("5. macOS machine preparation").docHeading(1).tocID("5-macos-machine-preparation")

        DocText(#"""
        There is no portable default for every piece of harness equipment. Install or select tools through the host's normal toolchain mechanisms and let the scripts discover them; do not hard-code one machine's installation root in repository content. The integration gate needs or uses:
        """#)

        DocText(#"""
        - `swiftq` and `nice` for shared-machine compile discipline;
        """#)

        DocText(#"""
        - a Swift toolchain whose Embedded Swift standard libraries cover `aarch64-none-none-elf`, `x86_64-unknown-none-elf` and `riscv64-none-none-eabi` for the compile and execution probes;
        """#)

        DocText(#"""
        - `qemu-system-aarch64`, `qemu-system-x86_64`, `qemu-system-riscv64` and a `timeout` command for machine execution probes;
        """#)

        DocText(#"""
        - Clang, `lld-link`, `ld.lld`, `llvm-nm`, `llvm-objcopy` and related LLVM object tools for the transfer and object-inspecting probes;
        """#)

        DocText(#"""
        - `mformat`, `mcopy`, `mmd`, `openssl`, `python3` and `truncate` for the UEFI transfer probes;
        """#)

        DocText(#"""
        - EDK II firmware images through `QEMU_FIRMWARE` or the explicit variables in section 2.2;
        """#)

        DocText(#"""
        - `swtpm` for the measured-boot cold-remount qtest;
        """#)

        DocText(#"""
        - LLDB for the stop-guest serial-debugger validation;
        """#)

        DocText(#"""
        - a Metal-capable Mac for hosted Metal and Metal guest validation.
        """#)

        DocText(#"""
        The script resolves LLVM tools through `PATH`, `xcrun` or a discovered Homebrew LLVM installation without writing machine paths into the tree. If a tool is absent, the corresponding row is missing evidence. Do not delete the diagnostic or weaken the probe merely to make the output quiet.
        """#)

        DocText("6. Release packaging validation").docHeading(1).tocID("6-release-packaging-validation")

        DocText(#"""
        Release packaging is an independent trust boundary. The detailed contract is ../packaging/README.md; the operational rules are:
        """#)

        DocText(#"""
        1. Validate the publication directory with `tarwin-package-check` before it is served or copied.
        """#)

        DocText(#"""
        2. Pack it into the reproducible TPK1 artifact with `tarwin-package-pack`.
        """#)

        DocText(#"""
        3. Use `tarwin-package-pack validate` for end-to-end artifact authentication. `verify` proves object bytes match the archive index; `validate` also extracts and authenticates the train under installation trust and checks the self-describing header against the signed manifests.
        """#)

        DocText(#"""
        4. Stage carried media, bootable recovery media, recovery volume/disk images, complete release layouts, mirror trees, macOS transport archives and macOS attachable release disk images only from authenticated input, then run the matching `*check` command.
        """#)

        DocText(#"""
        Representative commands are:
        """#)

        DocCode(#"""
        tarwin-package-check --publication <directory> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack validate --package <archive> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack bootimage --package <archive> --output <volume-image> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack releasecheck --release <release-directory> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack macosimage --release <release-directory> \
          --output <release.dmg> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack macosimagecheck --release-disk-image <release.dmg> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack macosarchivematerialize --release-archive <release.zip> \
          --output <release-directory> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack macosimagematerialize --release-disk-image <release.dmg> \
          --output <release-directory> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack releasebundle --package <archive> --output <bundle> \
          --recovery-boot-set <archive> --recovery-signature <signature> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack releasebundlecheck --release-bundle <bundle> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        
        tarwin-package-pack mirrorfetch \
          --host <host> --release-prefix <release-prefix> --output <archive> \
          --release-root <root-certificate.der> \
          --boot-driver <archive-member>
        """#, language: "sh")

        DocText(#"""
        Repeat `--boot-driver` in installation-policy load order and supply platform roots, revocations, trust policy, time and security floor exactly as release policy requires. The packaging README defines those options and the remaining `media`, `bootmedia`, `bootdisk`, `release`, `macosarchive`, mirror, metadata and catalog forms.
        """#)

        DocText(#"""
        `mirrorfetch` closes the served-mirror reproduction loop. It fetches the release metadata and every object of both slots and every edition through the device's HTTP range transport, authenticates the assembled publication under installation trust before writing output, reproduces the canonical TPK1 archive and requires exact equality with the metadata's bound size and SHA-256. A mirror whose objects authenticate as one train but whose metadata or reconstruction binds another produces no output. Metadata is discovery evidence, not trust: a mirror that consistently omits an edition reproduces the smaller publication it describes, so release automation must compare the reproduced digest with the artifact digest it intended to publish.
        """#)

        DocText(#"""
        The macOS ZIP64 transport archive and the read-only uncompressed UDIF release disk image are macOS-native transport forms of an already authenticated release layout. Neither is a substitute for archive authentication, boot-set authentication or mirror discovery validation. The disk image's media bytes are a deterministic MBR-partitioned FAT volume carrying exactly the six release artifacts followed by `release.trl` at the volume root; the package formats that volume itself, so host disk-image, partitioning and formatting tools are not part of production. UDIF checksums are transport corruption evidence for macOS, never installation trust. `macosimagecheck` rejects noncanonical UDIF, partition, FAT and root-namespace bytes, extracts the exact namespace privately and then applies the same installation validation as `releasecheck`. As a disk-image-specific check it also requires the authenticated inventory to imply the same deterministic FAT geometry, partition table and disk length. The image is a transport for the install contract, not a seventh inventoried release artifact. `macosimage` never replaces an existing output. Likewise, `.DS_Store` and `._*` names are tolerated only as macOS metadata in carried-media layouts; recovery never interprets them.
        """#)

        DocText(#"""
        The two `materialize` forms are the only supported return path from those transports to a release layout. They decode into a private sibling, apply the same canonical transport checks as the corresponding checker, authenticate that exact tree under installation trust, synchronize it and rename it only after success. Never unpack a transport with a general-purpose host tool and treat the result as installable: malformed or unauthentic input must leave no operator-visible release directory.
        """#)

        DocText(#"""
        Release CI ships the install layout and its two macOS transports as one family, because validating `release/`, `release.zip` and `release.dmg` separately proves each artifact authentic but not that all three belong to the same train. `releasebundle` authenticates the package and recovery pair before the layout is written, produces both transports from that same staged layout and publishes the whole bundle below a private sibling, synchronized and renamed only when all three outputs are complete. `releasebundlecheck` validates `release/` exactly as `releasecheck` and then both transports end to end, requiring each transport's authenticated release report to equal the layout's report exactly; a valid transport from a different release therefore fails closed beside the wrong layout. The bundle's `release.trb` TRB1 inventory is canonical fixed-width transport evidence: it names the train, security version and target system root and binds `release/release.trl`, `release.zip` and `release.dmg` in that order by size and SHA-256, with a trailing digest of the inventory itself. Validation rejects malformed, substituted or mismatched inventory and object evidence. Foreign, missing or wrongly typed bundle entries fail before validation, while `.DS_Store` and `._*` names at the bundle root are ignored as macOS metadata. The transports and TRB1 remain transport forms: installation trust still comes only from the signed train and recovery boot set inside `release/`.
        """#)

        DocText(#"""
        Every operator-visible packaging output, whether one artifact or a staged directory tree, is durability ordered. It is written below a private temporary sibling; complete bytes and, for a tree, directory entries are synchronized children before parents before the root rename; and the output directory chain is synchronized upward after the rename. macOS uses its full power-cut barrier where the volume provides one. A barrier failure fails the operation, so successful release automation means the output's bytes and names were ordered, not merely written.
        """#)

        DocText(#"""
        Newly packed TPK1 artifacts use canonical format version 2, which stores each distinct object size/digest extent once while extraction still writes every record independently. Format-version-1 archives remain canonical input for historical releases: staging preserves the input archive's supported format and exact validation reproduces that same version rather than rejecting it for predating shared extents.
        """#)

        DocText(#"""
        The package validation suite is part of the root integration gate. For a targeted packaging change, run only the changed suite through the queue, for example:
        """#)

        DocCode(#"""
        swiftq run swift test --package-path packaging --filter <changed-suite>
        """#, language: "sh")

        DocText(#"""
        Repository release automation is stricter than that development-filtered run: it invokes release-validation filters with `swift test -c release` so debug-only conditional compilation, assertions or optimizer-visible behavior cannot stand in for the optimized artifacts being published. A debug filtered run remains useful development evidence, not release-validation evidence. Linux release artifact validation also inspects the ELF program interpreter: a dynamically linked executable must carry exactly the platform loader (`/lib64/ld-linux-x86-64.so.2` or `/lib/ld-linux-aarch64.so.1`); a toolchain, foreign-architecture, duplicate, malformed, unreported or missing interpreter fails validation rather than producing an artifact that cannot start on the target system. Push and pull-request validation also run a lighter release-plan smoke when package manifests, mirror-boundary files, validation sources or vetted plugin inputs change. The smoke uses the same planner as manual release dispatch to plan every currently source-containable registered Linux release against the real checkout. MeshScale is explicitly deferred while its closure still has a remote Swift package dependency; that deferral is printed evidence of the boundary, not a silent pass. The smoke proves registry and closure wiring, not that any artifact was built or booted.
        """#)

        DocText("7. Minimum coherent validation for a change").docHeading(1).tocID("7-minimum-coherent-validation-for-a-change")

        DocText(#"""
        Use the smallest evidence that actually exercises the change:
        """#)

        DocText(#"""
        - Package logic: the package's filtered behavioral test.
        """#)

        DocText(#"""
        - Kernel-profile or freestanding source: the package's own embedded gate, plus `conformance/check-embedded.sh` when cross-module composition is affected. The conformance script queues its compiler jobs through `swiftq`.
        """#)

        DocText(#"""
        - Boot-chain behavior: the narrowest `boot-tests.sh --only=<area>` and architecture selection that covers the change; use `--print-plan` first when selecting an unfamiliar area.
        """#)

        DocText(#"""
        - End-to-end boot boundary movement: rerun the boot that moved and update `boundaries.tsv` with the harness recording mode in the same change.
        """#)

        DocText(#"""
        - Hosted kernel/task behavior: the targeted Tarwind, task or hosted conformance filter, then `conformance/hosted-e2e/check.sh` when task lifecycle, storage or boot witnesses are affected.
        """#)

        DocText(#"""
        - Release artifact behavior: the targeted packaging suite plus the exact artifact check command whose contract changed.
        """#)

        DocText(#"""
        - Documentation-only change: no compile is required, but reread the owned files for consistency, check every harness-wiring statement against the script or registry it describes, and never introduce instructions that bypass `swiftq`.
        """#)

        DocText(#"""
        A complete integration pass is `sh platform-tests.sh`; it is deliberately broad and long. A green targeted test is not a claim that the whole gate or a boot matrix row passed.
        """#)

        DocText("8. Documentation update rules").docHeading(1).tocID("8-documentation-update-rules")

        DocText(#"""
        When a milestone lands, update the durable records in the same request:
        """#)

        DocText(#"""
        - behavior or API contract: the package specification/readme;
        """#)

        DocText(#"""
        - design choice: `decisions.md`;
        """#)

        DocText(#"""
        - requirement evidence or remaining boundary: `coverage.md`;
        """#)

        DocText(#"""
        - landed-sequence audit: `spec-audit.md` when the audit lane folds it;
        """#)

        DocText(#"""
        - operator command, host requirement or evidence interpretation: this file.
        """#)

        DocText(#"""
        Do not write unimplemented roadmap behavior as present tense. Use exact evidence language: implemented, integration-tested, booted under QEMU, recorded as an implementation boundary, unavailable, or not yet wired.
        """#)
    }
}
