import DocKit

/// Specification audit for §34, Conformance and performance. Status: Gap.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 34491–35657.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§34 Conformance and performance — Gap", path: "tarwin/spec-audit/systems/34-conformance-and-performance")
enum Section34ConformanceAndPerformanceAudit {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Gap")
            .docAttribute("audit-status", "gap")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs; parent continuation indentation is structural metadata rather than whitespace that extraction can normalise away. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 34491–35657. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "34491-35657")
            .docAttribute("audit-source-sha256", "b3242cad924ab204aad22a85792ada1aefa35cfdd52059bf1d6acf6ebb5e233f")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17360 (the changes of 17337, 17339, 17343, 17346, 17353, 17355
          and 17360; read, not run), §34.1. `platform-tests.sh` now runs 28 driver
          host suites including virtio and tvgpu, 66 kernel primitive/platform/file-
          system package suites and the existing 17 nested kernel, TRFS-reference,
          reference-VMM and device-model suites; tvgpu's MosaicMetal cases remain
          conditional on Metal, while drivers/rtc, drivers/usb and the kmetal-driver
          packages remain excluded by the macOS-platform-floor conflict. The x64
          wired-interrupt and aarch64 instruction-cache probes are executable target
          evidence but are not wired into the root platform gate in this interval.
          The loader probe fixture build was repaired, and the medium-anywhere rv64
          codegen flag landed and was reverted inside the interval, leaving no net
          probe contract change. No accepted §34 suite, physical-machine row or
          performance gate is claimed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "34493-34505")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16162, 16168, 16169, 16173, 16187, 16189,
          16198 and 16202; read, not run), §34. Platform testing now wires every
          portable profile gate and execution probe it can reach, reports missing
          emulators, missing watchdog tools and the probes' own exit-77 host limitation
          as not run rather than as evidence, and selects only architectures the host
          can emulate. Hosted security conformance remains explicitly supplemental
          mechanism evidence, not acceptance-catalog keys. Object kernel benchmarks,
          the publication benchmark and host-page-sized guest benchmark storage improve
          measurement infrastructure, and the rv64 user-copy recovery probe is added.
          No new accepted §34 suite, physical-machine row or performance gate is
          claimed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "34507-34517")

        DocMarkdown(#"""
        Folded at 16161 (the conformance changes of the interval; read, not run),
          §34.1. The interval adds exact edge oracles for launch/job, vector state,
          thread-control blocks and call observers; target probes for x64 and rv64
          user-mode system-call entry; hard-lockup and CPU bring-up composition
          validation; expanded on-target security cases; hosted power wake/thermal and
          exception lifecycle suites; TCP connection, paired-traffic and probe scale
          populations; block-scheduler fuzzing; image reproducibility and embedded
          loader probes; boot-chain/platform integration wiring; and mechanical
          case-layout normalisation for power ports and block QoS. Each is useful
          narrow evidence, and several now run on emulated targets, but no §34 suite
          result or performance gate has been accepted on a reference ISA and the
          release-blocking conformance rows still stand. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "34519-34530")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15879, FZ-046 and FZ-047; read, not
          run), §34.1. The central decision log now defines what the TRFS
          journal and system-call-dispatch fuzz targets are required to mean:
          the former treats anchors, recovery, operation ordering and power-cut
          position as distinct hostile-input surfaces with independent oracles;
          the latter drives `dispatchCall` directly with hostile provider and
          observer doubles and compares gathering, observer ordering and result
          words exactly. This is design evidence only — no target, harness or
          kernel code changed in the sequence — so it neither closes a fuzz row
          nor supplies the missing three-architecture passing suites. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "34532-34542")

        DocMarkdown(#"""
        Folded at 15783 (the changes of 15727, 15744, 15747, 15750, 15756,
          15757 and 15773; read, not run), §34.1. Scale evidence now sustains
          every allocated object kind at 2,048 instances per kind — 61,440 live
          objects behind handles in one table — with exact kind lookup,
          wrong-type refusal, narrowed-right denial and teardown, and sustains
          the §32 hypervisor populations of 64 guest processes and 512 vCPUs
          with independent creator binding, busy entry, cancellation, idle
          blocking, interrupt wakeups and latched exit state
          (`conformance/scale/tests/ScaleConformanceTests/ObjectsScale.swift`,
          `HypervisorScale.swift`). The hosted channel case now uses the exact
          `ipc.channel` key, while supplemental hosted system-call evidence is
          explicitly `hosted.`; the syscall-dispatch fuzz target and the edge
          oracles add negative evidence described in sections 10 and 11, and
          the tvgpu wire test adds the hosted end-to-end GPU evidence described
          in section 22. All of this remains host component or hosted-machine
          evidence: no section-34 suite passes on aarch64, x64 and rv64 targets,
          so the section's Gap status is unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "34544-34560")

        DocMarkdown(#"""
        Folded at 15710 (the changes of 15639, 15673, 15677, 15692, 15695
          and 15707; read, not run). The hosted conformance adds the system-call
          dispatcher case (`SystemCallSuite.swift`), the user-copy case
          (`UserCopySuite.swift`), IPC and time cases (15692) and aligned
          channel evidence (15707); the scale suite adds machine and transport
          populations under §32's machine limits
          (`conformance/scale/tests/ScaleConformanceTests/MachineScale.swift`);
          and the TCP core tests are wired into the host registry. All of it is
          host-side evidence: the §34 gate's reference-device suites and
          Linux-comparison measurements stand unmet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "34563-34572")

        DocMarkdown(#"""
        Folded at 15604 (the changes of 15582, 15587 and 15594; read, not
          run). The hosted conformance registry gains the channel-message suite
          (the §16 entry: `ChannelMessageSuite.swift`, wired at
          `tarwin-arch-hosted/conformance/Sources/HostedConformance/Registry.swift:27`);
          the host conformance registry wires the `tarwin-image/bootopts` test
          target as `image.boot-options` in the boot-update suite
          (`conformance/Sources/HostSuites/Registry.swift:1728`); and the
          acceptance catalog carries `power.connected-standby` with its
          behavior-health envelope
          (`conformance/Sources/Acceptance/Section34BehaviorHealth.swift:87`,
          the guest case itself in the §26 entry). All of it is host-side and
          guest-harness evidence: the §34 gate's reference-device suites and
          Linux-comparison measurements stand unmet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "34574-34586")

        DocMarkdown(#"""
        Folded at 15580 (the change of 15561; read, not run). Every subsystem
          test target is now wired into the host conformance registry
          (`conformance/Sources/HostSuites/Registry.swift`), so the host suites
          enumerate the subsystem evidence rather than a hand-picked subset.
          Host-side evidence only; the reference-device gate stands unmet. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "34588-34593")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15461, 15462, 15463, 15481, 15501,
          15523, 15451 and 15503; read, not run). The conformance guest's
          remaining finite suites now capture strict behavior health
          (`conformance/guest/Sources/GuestCases/BehaviorHealth.swift`) and the
          power suite gains the connected-standby guest case; the hosted
          conformance adds the port and synchronous-call suites
          (`tarwin-arch-hosted/conformance/Sources/HostedConformance/PortSuite.swift`,
          `SynchronousCallSuite.swift`); the scale suite adds memory-object
          population, wait-on-address queues, peer death with traffic in
          flight, and service-call waits with donation chains at scale
          (`conformance/scale/tests/ScaleConformanceTests/MemoryObjectsScale.swift`,
          `WaitQueuesScale.swift`, `PeerDeathScale.swift`,
          `ServiceCallsScale.swift`); and the IPC benchmarks become
          noise-robust. All of it is host-side and guest-harness evidence: the
          §34 gate's reference-device suites and Linux-comparison measurements
          stand unmet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "34595-34610")

        DocMarkdown(#"""
        Folded at 15432 (the changes of 15332, 15333, 15345 and 15402; read,
          not run). Hosted IPC conformance now drives production ring ordering,
          capacity, idle notifications, wrong-side refusal, hostile cursors and
          completion-port/channel response-deadline-cancellation-close exactly
          once (`tarwin-arch-hosted/conformance/Sources/HostedConformance/IPCSuite.swift:6`
          to `:70`; `ChannelSuite.swift:76` to `:140`). Boot checks include the
          composed processors, boot-configuration scenarios exercise section-6
          admission end to end, and massive-scale evidence expands as in §32.
          These remain explicitly host/emulated component evidence; no §34
          on-target acceptance keys, physical-fleet evidence or Linux performance
          gate landed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "34612-34622")

        DocMarkdown(#"""
        Folded at 15365 (the change of 15302; read, not run). Hosted
          scheduling conformance now covers priority inheritance/donation through
          every wait channel, transitive propagation, work-interval accounting,
          placement and preemption-budget behavior on fresh hosted CPUs
          (`tarwin-arch-hosted/conformance/Sources/HostedConformance/SchedulingDepthSuite.swift:1`
          to `:12`, `:631` to `:665`). This deepens host evidence for the
          scheduling suite but remains explicitly non-target evidence; the §34
          acceptance gap and missing Linux performance gate are unchanged. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "34624-34632")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15265; read, not run). Massive-scale
          conformance is useful additional §34 development evidence: it exercises
          sustained §32 populations and reuse/churn behavior rather than constant
          boundary pins (`conformance/scale/README.md:1` to `:29`, the suites
          under `conformance/scale/tests/ScaleConformanceTests`). It remains host
          evidence over disconnected primitives, not execution of the kernel
          conformance suites on aarch64, x64 and rv64, and no Linux performance
          comparison changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "34635-34642")

        DocMarkdown(#"""
        Folded at 15225 (the changes of 15130, 15180, 15183 and 15199; read,
          not run). `platform-tests.sh` now names the complete x64/rv64 execution
          probe set, including memory routines, context switch, control flow,
          guest entry, live translation, preemption, IPI, shootdown, kernel-debug,
          machine-check, exception-vector, kernel-entry, user-copy, five-level
          paging, entropy, idle, floating-point, monitor-wait, processor identity
          and speculation entries (`platform-tests.sh:22` to `:62`); the audit did
          not run the script. `tarwin-arch-hosted/conformance` adds deterministic
          hosted execution: one fresh manually clocked `HostedMachine` per case,
          sequential execution, machine refusal as not-verified, and deliberately
          unacceptable hosted evidence headers (`tarwin-arch-hosted/conformance/Sources/HostedConformance/Runner.swift:9`
          to `:52`). Implemented cases cover object types/rights/signals and handle
          lifetime through production TarwinObject paths
          (`ObjectSuite.swift:4` to `:10`) and precedence/starvation, fairness,
          deadline admission, kernel floating-point brackets and lazy vector state
          through production `SchedulerHeart` (`SchedulingSuite.swift:5` to `:12`,
          `:380` to `:389`). This is valuable development evidence but not the
          §1.4/§34 target evidence: it is hosted, excludes interactive timing
          targets, covers only fragments of two suites, and cannot substitute for
          aarch64/x64/rv64 acceptance. The sync fuzz target joins the corpus as
          negative coverage (§15). No status change: section 34 remains Gap
          because no complete suite passes on the three target architectures and
          no performance gate is measured against Linux.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "34645-34667")

        DocMarkdown(#"""
        Folded at 14964 (the change of 14949; read, not run): the acceptance
          catalog's required-result keys now cover the behavior-health rows the
          collection seals — boot/update, QEMU-suite, security, storage and time
          health — so an archive missing a health row its case list implies is
          incomplete evidence rather than a silent pass
          (`conformance/Sources/Acceptance/Catalog.swift`). This repairs the
          join between the case catalog and the AC-047/AC-048 health shape; the
          standing suite gaps are unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "34669-34676")

        DocMarkdown(#"""
        Folded at 14905 (the changes of 14797, 14801, 14804 and 14822; read,
          nothing run here: the machine's Cairn daemon was killed by other agents'
          recovery scripts whenever a build was attempted, so no suite was
          started): the fuzz harness gains `endpoint-create` (FZ-044; section 21);
          the section-6 end-to-end matrix gains composition checks that reuse the
          matrix tools (`conformance/e2e/check-composition-boundaries.sh` with
          `CompositionScriptTests`, 14801) and adds them to the validation plan
          (`validate-section6.sh` and `ValidationPlanTests`, 14822); and the
          acceptance collection seals the security capability-only case's behavior
          health (AC-048: header `tarwin-security-health` v1, the binding rows,
          exactly one `security-behavior` row naming `capability-only`, the exact
          terminator, then raw observations; `completed-failed` and
          `failed-incomplete` fail, `incomplete` or malformed structure is
          unverifiable — `conformance/Sources/Acceptance/SecurityHealth.swift`).
          The last makes the finite on-target security admission sequence a
          machine-readable completion claim rather than a best-effort log. None of
          these closes the standing gap: no reference-device suite, Linux
          comparison gate or composed-kernel user-space boot exists. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "34678-34696")

        DocMarkdown(#"""
        Folded at 14593 (the changes of 14571 and 14572, SE-067 and AR-072;
          read, neither QEMU script run here): the conformance guest now has a
          Security case, `security.capability-only`, scored by
          `conformance/check-security-guest.sh`, and the rv64 kernel-debug SMP
          probe adds machine-wide debug evidence under `tarwin-arch-rv64/tests`.
          The first is on-target evidence for the capability-only admission
          predicate but explicitly not the hardware-attack or page-table portions
          of the Security suite; the second is probe evidence for §28.5 and §5.1,
          not a §34 reference-device pass. Neither closes the standing suite gap:
          no reference-device suite, Linux comparison gate or composed-kernel
          user-space boot exists. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "34699-34709")

        DocMarkdown(#"""
        Folded at 14570 (the change of 14526, LD-154; read, not run): the
          conformance guest's Loader and code-signing cases now judge a signed
          native image of the machine the guest boots on. On aarch64 that remains
          the loader interoperability boot set's signed initial process; on x64 and
          rv64 `tarwin-loader`'s `probe-fixture` host tool writes the machine's
          signed fixture at guest-build time only after the kernel loader admits it
          under its pinned root, and `build.sh` links the selected image and root
          certificate into the guest (`conformance/guest/README.md:379` to `:385`,
          `guest/boot/loader-fixture.S`). The cases pin that certificate as their
          only trust anchor. This removes the previous cross-architecture-image
          substitution from the guest evidence. It does not make the x64 or rv64
          signer independent of the loader project, does not supply a process or
          pager for page-in, and does not make the QEMU guest the reference-device
          or composed-kernel suite §34 requires. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "34711-34724")

        DocMarkdown(#"""
        Folded at 14096 (the changes of 13995 and 14096; `ChannelWireFuzzTests`
          run here, 3 passed; the rest read, not run): the QEMU guest harness now
          preflights `nice`, `timeout` and the architecture's emulator before
          building, exits 2 for missing harness tools, and the host-suite registry
          marks the QEMU guest scripts as timeout-using. These changes make absent
          harness evidence distinct from a failed kernel assertion. The fuzz
          harness gains `channel-wire` (FZ-042), its 41st target at 14096, with
          seed, hostile-path and mutation tests passing here. **Standing gaps:**
          the target is host evidence over package products, not continuous
          coverage-guided fuzzing on the three kernel targets; no reference-device
          suite, Linux comparison gate or composed-kernel user-space boot exists.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "34726-34737")

        DocMarkdown(#"""
        Folded at 13808 (the changes of 13737, 13796 and 13808; read, not run):
          the section 6 validation tests now cover combined case-target evidence
          and stale-boundary failure through the production validator
          (`conformance/e2e/Tests/BootChainEvidenceTests/ValidationPlanTests.swift`),
          `conformance/e2e/run.sh` accepts `TARWIN_E2E_WORK` for a named
          boot-validation work directory with behavior tests, and the TRFS CPU-AES
          guest has an x64 boot half (`trfs/tests/CpuAesGuest/X64Boot.S`,
          `X64.ld`, `check.sh`). These strengthen harness coverage and determinism.
          None was run here, and none is the missing reference-device conformance
          suite or a composed-kernel boot to user space. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "34739-34748")

        DocMarkdown(#"""
        Folded at 13729 (the changes of 13699, 13706, 13709, 13716, 13717 and
          13721; read except the targeted fuzz tests noted in section 23):
          conformance bookkeeping now expects allocator, loader and boot
          behavior captures in the QEMU suite, tracks `powerSleep`, and relates
          native-RTC, NUMA-limit and hosted scheduling suites to their cases. The
          virtio transport fuzz harness is layout-exact, late-loaded TLS has
          production-form package machinery, the stale rv64 boundary label is fixed,
          HV-033 closes the SVM target-register fuzz defect, and LibTessera file
          calls use their contract names. These are narrow package and evidence
          advances; the system-exit and virtio transmit-header defects remain open
          and no e2e matrix or composed kernel ran. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "34750-34760")

        DocMarkdown(#"""
        Folded at 13693 (the changes of 13665, 13668, 13672, 13682 and 13686;
          read except the two `CounterTrack` tests noted in section 28): the x64
          platform stand-in is now owner-built, virtio-net receive TSO has driver
          tests, Perfetto counter interning has behavior and scale tests, hosted
          event registration/cancellation no longer scans every registration, and
          `system-exit` joins the hypervisor fuzz corpus. The fuzz target's open
          `arm-malformed-esr-accepted` finding is evidence of missing §23/§34
          conformance, while the pre-existing virtio transmit-header defect remains
          open. The hosted event-queue change is test-harness performance hygiene,
          not kernel evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "34762-34771")

        DocMarkdown(#"""
        Folded at 13659 (the changes of 13586, 13610, 13618 and 13624; read, not
          run): the conformance registry now names the aarch64 SME state probe, the
          probes guest carries `probes.overhead`, and the scheduling guest carries
          native `time.clock-page` and `time.timer-deadlines`; the section 6 matrix
          also distinguishes UEFI recovery boundaries by chain. These are useful
          additions to the evidence graph. None was run here, the SME probe can
          report an environmental boundary where SME2 is absent, the probe-overhead
          case does not itself apply the 50 ns reference budget, and the new time
          cases are QEMU guest evidence rather than proof of a production timer
          composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "34773-34782")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13401, 13450, 13467, 13503, 13507,
          13537 and 13567; read, not run), §34.1 and §34.6. The section 6 matrix is
          now a single validator over boot-boundary boots, tarboot handoff and slot
          scenarios, soft reboot and recovery scenarios, with tree-snapshot tests
          proving boundary recording, output shapes, the KVM preference and exact
          recovery outcomes. The TRFS block-volume guest gained x64 entry evidence,
          and `svm-exit` joined the hypervisor fuzz corpus. **Important negative
          evidence:** that fuzz target records the still-open defect
          `exception-target-register-nonzero`; a fuzz target that has found a defect
          is evidence of the missing conformance, not a passed matrix row. The e2e
          matrix still has no freestanding kernel image or device workloads for most
          sections. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "34784-34795")

        DocMarkdown(#"""
        Folded at 13072 (the changes of 12998, 13006, 13023 and 13072; read,
          not run). The acceptance collector's strict behavior-evidence vocabulary
          now covers the allocator and signed-image loader cases: the shared
          checker (`conformance/Sources/Acceptance/BehaviorHealth.swift:9` to
          `:37`) requires the exact behavior rows, rejects duplicates, omissions
          and malformed structure as unverified, and makes `completed-failed` or
          `failed-incomplete` a failure. The soft-reboot probe has an end-to-end
          entry point (`conformance/e2e/soft-reboot.sh`) and hosted PCI hot-plug
          now exercises the real slot state machine against register behavior.
          These additions strengthen what a pass means. They do not change the
          suite's standing gap: nothing here is a pass on reference hardware, the
          soft-reboot probe is not the production chain, and hot-plug evidence is
          still hosted or emulated rather than a device suite on target.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "34797-34809")

        DocMarkdown(#"""
        The collection and checking harness exists (`conformance/`, see its
          README). It states that host and QEMU results "are not … §34 suite passes".
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "34810-34811")

        DocMarkdown(#"""
        §34.1: no suite has run on a reference device. On aarch64, x64 and rv64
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
          `check-loader-guest.sh`, AC-032) and, since LD-147, a sixth, `loader.trust-state`
          (the kernel's trust state and image catalog; all six passed on the
          three machines when LD-147 was written) and six Trace cases (see §28;
          `check-trace-guest.sh`, AC-033) on the three machines. Neither script
          was run to a result here at 2679 (see section 28).
          What the Loader cases did not show before 14526, by AC-032's
          own statement, was admission of a signed image of the machine under test:
          the one signed image was aarch64, so x64 and rv64 ran the admission code
          over it and no signed image of their own target. LD-154 closes that
          target-form limitation in the guest: the cases now run over a signed
          native image of the machine the guest runs on, aarch64 still using the
          interoperability boot-set image and x64 and rv64 using the signed
          probe fixture written at guest-build time only after the kernel loader
          admits it under its pinned root (`conformance/guest/README.md:379` to
          `:385`, `guest/boot/loader-fixture.S`, decision LD-154). The fixture is
          probe-only signed test data, so this is not an independent signer for
          x64 or rv64; a page-in remains the loader's verification of a frame the
          case owns, with no process or pager. The loader execution probe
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
          loss, §29). The README's table had 41 targets at 14096
          (`channel-wire` the 41st); its open findings there are the HID usage
          ordering defect and the malformed-aarch64-system-exit defect, while the
          virtio transmit-header defect remains in the target's own known-issue
          list. **Gap:** it is a host program
          over the packages' public products; its coverage signal is the behavior
          classes a target reports, not compiler edges (decision FZ-002); nothing
          here shows it running continuously or on the three kernel targets.
          §34.2: no gate has been measured against Linux.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "34812-34893")

        DocMarkdown(#"""
        At 2651, the end-to-end boot record: `conformance/e2e/run.sh --record`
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "34895-34907")

        DocMarkdown(#"""
        At 2750 (the change of 2737, authored on 2630). The ring fuzzer holds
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "34909-34923")

        DocMarkdown(#"""
        §34 fuzzing at 2892 (FZ-016, FZ-017, folded at 2904): the fuzzer has a
          thirteenth target, `vmx-guest`
          (`conformance/fuzz/Sources/HypervisorFuzz/VMXGuestFuzz.swift`,
          `VMXGuestModel.swift`), which holds every VM entry of `VMXGuestCpu`
          to a processor model of its own. Its landing records four defects in
          `tarwin-hv` as open findings with replayable seeds
          (`conformance/fuzz/README.md`, "Open findings"). They are §23
          defects found by the harness and not yet fixed at 2904; this audit
          did not replay the seeds.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "34925-34933")

        DocMarkdown(#"""
        At 3525, the end-to-end boot record after the change of 3100 (read,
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "34934-34944")

        DocMarkdown(#"""
        §34 fuzzing at 3633 (FZ-018, FZ-019, the change of 3610; tests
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "34946-34961")

        DocMarkdown(#"""
        §34 fuzzing at 4111 (FZ-020, the change of 3859; read, not run): the
          fuzzer gained the harnesses `hid` and `input-ring`
          (`conformance/fuzz/Sources/InputFuzz`), which judge `HIDInput`'s
          report-descriptor and report parsing against a reader of their own
          with three verdicts (sound, malformed, undecided), and the Input
          ring's records. No campaign length or finding is recorded for them
          here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "34962-34968")

        DocMarkdown(#"""
        §34 fuzzing at 4400 (FZ-021, the change of 4349; read, not run): the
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "34970-34983")

        DocMarkdown(#"""
        Folded at 4484 (AC-038 and AC-039, the change of 4482; read, not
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "34984-34997")

        DocMarkdown(#"""
        At 4943, the end-to-end boot record after the change of 4862 (read,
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "34999-35034")

        DocMarkdown(#"""
        At 4943: section 38 of the specification has 44 rows after TW-044
          and the acceptance catalogue's decision cases are `(1...39)`
          (`conformance/Sources/Acceptance/Catalog.swift:77`), so the
          expectation of `decisionCasesTrackTheNormativeAppendixBLog` the 2750
          entry describes is false for TW-040 to TW-044. Counted from the two
          files, not by running the test; the catalogue is its owner's to
          extend.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "35035-35041")

        DocMarkdown(#"""
        Folded at 5259 (AC-040, the change of 5216; read, not run: the check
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "35043-35113")

        DocMarkdown(#"""
        §34 fuzzing at 5363 (FZ-023, the change of 5302; read, not run): the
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "35115-35128")

        DocMarkdown(#"""
        §34.1 at 5719 (the changes of 5684 and 5664; read, not run). The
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "35130-35141")

        DocMarkdown(#"""
        Folded at 6370 (the change of 6210; read, not run), §34.1. The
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "35142-35154")

        DocMarkdown(#"""
        Folded at 6700 (the changes of 6529 and 6642; 6529 read, not run),
          §34.1.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "35156-35157")

        DocMarkdown(#"""
        `conformance/e2e/run.sh` now works from its own directory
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
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "35158-35169")

        DocMarkdown(#"""
        The host-suite registry has the same 261 entries; the entry of
            `check-probes-guest.sh` now relates ten more cases
            (`conformance/Sources/HostSuites/Registry.swift:681` to `:687`),
            the on-target Probes cases recorded in section 27. With them the
            guest has a case for every Probes key of §34.1 except
            `probes.signed-native` and `probes.resource`; "overhead" still has
            no on-target case.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "35170-35176")

        DocMarkdown(#"""
        Folded at 7069 (the changes of 6763, 7025 and 7059; read, the e2e
          run not made here), §34.1.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "35178-35179")

        DocMarkdown(#"""
        The host-suite registry
            (`conformance/Sources/HostSuites/Registry.swift`) has 262 entries,
            96 of them scripts: one more than at 6700, `probe.x64.idle-wait`
            (`:1081`, AX-056, section 26). Not registered, added since: the
            tests of `drivers/usb-audio` (7059) and of `tarwin-sched/ports`
            (6873). Those of `drivers/usb-serial` and
            `tarwin-gpu/gpu-memory` and the probes
            `tarwin-power/power-ports/tests/HaltIdleProbe/run.sh` and
            `tarwin-mm/ports/tests/UserTranslationsProbe/run.sh` are still not
            registered.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "35180-35189")

        DocMarkdown(#"""
        `conformance/e2e` (7025): the harness now reads a fifth stage word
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
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "35190-35203")

        DocMarkdown(#"""
        **Gap, made visible by the record (§6.1, §19.1):** the linked
            aarch64 kernel goes one stage less far when it is booted the way
            §6.2 boots a UEFI platform than when it is entered with a device
            tree. The repair is the composition owner's (the interrupt
            controller from the ACPI MADT).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "35204-35208")

        DocMarkdown(#"""
        The record still says x64 and rv64 do not compose (the stack-depth
            check, `TARWIN-K0002`; `README.md:207`). Neither was built here.
            The aarch64 image was built here at 7069 and composes partially
            (section 8). No boot reaches `kernel-core`, and no conformance
            suite runs on a booted kernel: the status of the section does not
            change.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "35209-35214")

        DocMarkdown(#"""
        Folded at 7266 (the changes of 7133 and 7244; read, not run), §34.1.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "35216-35216")

        DocMarkdown(#"""
        The fuzzer gained the harness `tvmm-migration` (FZ-026;
            `conformance/fuzz/Sources/TvmmFuzz/MigrationFuzz.swift:25`,
            `MigrationReference.swift`, `MigrationSeeds.swift`; registered at
            `Sources/FuzzTargets/Targets.swift:29`; three tests in
            `tests/TvmmFuzzTests/TvmmMigrationFuzzTests.swift`, under the
            registry's `fuzz.tvmm`). See section 24. Like the other device and
            monitor targets it is not fuzzing "of the system-call interface
            and of rings".
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "35217-35224")

        DocMarkdown(#"""
        The `pci-config` finding (`access-outside-configuration-space`) is
            no longer listed: the defect was closed in `tarwin-device` at
            6268 (section 19, the entry folded at 6370) and the harness now
            follows it (`tests/FirmwareFuzzTests/FirmwareFuzzTests.swift:8`,
            an empty known set). This supersedes "`pci-config` ... still
            open" in the entries of 4111, 4400 and 5363 above. Eight findings
            are listed (`conformance/fuzz/README.md:73` to `:80`): four of
            `vmx-guest`, `hid`, `virtio-guest` and two of `tvmm-nat`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "35225-35232")

        DocMarkdown(#"""
        The host-suite registry still has 262 entries, 96 of them
            scripts: the tests added by 7073, 7088, 7118, 7146 and 7253 run
            under entries that name their packages' test targets, and
            nothing was added for them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "35233-35236")

        DocMarkdown(#"""
        **Update at 7724 (the changes of 7582 and 7714; read, not
            run):**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "35238-35239")

        DocMarkdown(#"""
        The fuzz harness gains the target `tvmm-fs` (FZ-027), under
              the registry entry `fuzz.tvmm`. Ten findings are now listed
              (`conformance/fuzz/README.md:74` to `:83`): the eight above and
              two of `tvmm-fs`, recorded in section 24. Like `tvmm-block` it
              is not fuzzing "of the system-call interface".
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "35240-35244")

        DocMarkdown(#"""
        The host-suite registry has 269 entries, 98 of them scripts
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
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "35245-35255")

        DocMarkdown(#"""
        At 7798 the registry still has 269 entries (no change of 7725
              to 7798 touched it). Not registered, added since: the tests of
              `drivers/usb-bluetooth` (7775); those of
              `tarwin-device/device-memory` still are not. The tests added by
              7753, 7770 and 7774 run under `loader.core`, the entry with the
              filter `TarwinUpdateTests`, and `device.core`.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "35256-35261")

        DocMarkdown(#"""
        At 7912 the registry still has 269 entries. The conformance
              guest gained the case `trace.stop-all` (7877, OB-072; section
              28), which `conformance/check-stop-guest.sh` runs with LLDB;
              the script is in no entry of the registry, so the catalogue's
              `trace.stop-all` still rests there on the three host entries
              that name it as a related case (`Registry.swift:471`, `:572`,
              `:1127`). `trace.release-no-debugger` has no guest case.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "35262-35268")

        DocMarkdown(#"""
        At 8116 the registry still has 269 entries (no change of 7913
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
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "35269-35284")

        DocMarkdown(#"""
        Folded at 9032 (the changes of 8808 and 8848; read, not run).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "35286-35286")

        DocMarkdown(#"""
        8808: `conformance/e2e/boundaries.tsv` has 25 rows. The row
            `x64 staged-kernel` records the composed x64 kernel entered at
            `kernel-entry` and stopped at `kernel-bootstrap` with the reasons
            `kernel-composition-partial` and `kernel-stopped-at-virtual-stage`:
            QEMU's emulated processors enumerate no IBRS, so the architecture
            package's speculation admission refuses them at trap installation (§25.8, "enhanced IBRS
            or the architecture's equivalent"), as the composition's README states. This is a refusal the
            specification requires, recorded as where the boot ends; it is
            not evidence that the x64 image runs further on a processor the
            admission accepts, which no row has.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "35287-35296")

        DocMarkdown(#"""
        8848 (IP-081), §34.2 "IPC round trip (against futex, pipe and
            Unix-socket ping-pong) | ≤ Linux". The two sides of the row now
            exist (section 16's entry). **What the gate still lacks:** the
            Tarwin side runs over a `RoundTripKernel` the tests and the
            kernel package's test host provide
            (`tarwin-ipc/kernel/Tests/TarwinIPCKernelTests/RoundTripWorkloadTests.swift`),
            not on reference hardware under a booted Tarwin, so no Tarwin
            value has been compared with a Linux value on one machine; the
            three identifiers `ipc.pipe`, `ipc.unix-socket` and `ipc.futex`
            take the same Tarwin round trip (IP-081 item 6), which is the
            harder reading of the row for Tarwin only where futex is the
            cheapest Linux workload, as the row states. The status of the
            section does not change.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "35297-35309")

        DocMarkdown(#"""
        The entries the changes of 8597 (GP-058, the doorbell case on
            x64), 8827 (ST-070, the exFAT server, section 20), 8851 (GP-059,
            section 22), 8855 (LD-144, section 7), 9011 (MM-219, section 14)
            and 9013 (VM-057, section 24) wrote were found in place and
            read against the symbols they cite
            (`KernelGpuFootprints.swift:59`, `ImageCatalog.swift:167`,
            `ImageCatalogBuild.swift:64`, `TarwinExFAT/FileSystem.swift`,
            `KernelLargeRange*.swift`, `NetworkReceive.swift:58`). They
            stand, with one correction in section 14 (the linked kernel does
            start a heap). None of `KernelGpuFootprints`, `ImageCatalog` and
            `ExFatFileServer` is named by a source outside its own package
            and tests (searched every package and `tessera/build`), which
            those entries' own gap sentences say.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "35310-35322")

        DocMarkdown(#"""
        Folded at 9418 (AC-044, the change of 9295; IP-083, 9414; the
          change of 9365; read, none run). §34.1: the on-target System calls
          suite gained the time and clock calls (the section 17 entry of the
          same date), and the host suite registry gained `TarwinIPCMemoryTests`
          under the case `ipc.ring` (`conformance/Sources/HostSuites/Registry.swift:567`).
          The change of 9365 edits the wording of `conformance/e2e/README.md`
          only. No row of §34.1 or §34.2 changes status: the guest image and
          the end-to-end boots were not built or run here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "35323-35330")

        DocMarkdown(#"""
        Folded at 9598 (FZ-030, the change of 9525; HV-031 and VM-059,
          9537; read; `TvmmFuzzTests` and
          `HypervisorFuzzTests` of `conformance/fuzz` run here at 9598),
          §34.1's System calls row ("continuous coverage-guided fuzzing"). The harness gained the `gpu-memory` target
          (the section 22 entry of the same date).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "35331-35335")

        DocMarkdown(#"""
        **Finding, the fuzz harness's owner's to fix: the harness fails
            on main.** `swift test --filter 'TvmmFuzzTests|HypervisorFuzzTests'`
            ended with 8 of 14 `TvmmFuzzTests` and 1 of 4
            `HypervisorFuzzTests` failing. Five failures are the harness not
            following a correction that landed:
            `seedGuestsAreJudgedFromAttachToFault`
            (`tests/TvmmFuzzTests/TvmmIommuFuzzTests.swift:11`) and
            `noGuestOrVMMMakesTheKernelLoadStateTheProcessorRefuses`
            (`tests/HypervisorFuzzTests/VMXGuestFuzzTests.swift:39`) report
            "Known issue was not recorded", since VM-059 and HV-031 corrected
            what their known sets name (`dma-before-driver-ok`; the four of
            `vmx-guest`); the three socket-switch tests
            (`TvmmVsockFuzzTests.swift:7`, `:27`, `:44`) report
            `sound-open-refused` and never reach the edge `message:refused`,
            since the model (`Sources/TvmmFuzz/VsockGuestFuzz.swift:235`)
            opens connections of messages without `guestAccepted(seqpacket:)`
            having been called, which VM-059 now refuses
            (`tvmm/Sources/TVMM/VsockSwitch.swift:401`), and `:53` reports
            the known `unnegotiated-kind-sent` as not recorded.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "35336-35354")

        DocMarkdown(#"""
        **Not established here, `tvmm`'s owner's or the harness's:** the
            two NAT tests (`TvmmNatFuzzTests.swift:11`, `:33`) report
            `frame-without-notice` (the model's rule at
            `NatGuestFuzz.swift:674`: after the engine said it had nothing,
            it says when it has something), with counterexamples
            `400100000200ffff073f` and two longer ones in the run, and their
            known findings (`frame-longer-than-asked`,
            `frame-from-guest-address`) are no longer recorded;
            `NatEngine.receivePacket` leaves a connection "due for a reader
            that has" room and does not call `onDeliverable` while a read is
            in progress (`tvmm/Sources/TVMM/Nat.swift:259` to `:310`,
            VM-057), which is where the rule and the engine may differ. The
            two file-system tests (`TvmmFsFuzzTests.swift:13`, `:36`) report
            `unsound-frame-succeeded` (a frame the model holds malformed is
            answered with success, `FsHostModel.swift:693`), and their known
            findings (`advertised-write-size-refused`,
            `advertised-read-size-refused`) are no longer recorded. Whether
            the model or the device is right in these two was not decided by
            this audit; §24.3 with Virtio 1.3 is what decides it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "35355-35373")

        DocMarkdown(#"""
        **Stale text:** the "Open findings" table of
            `conformance/fuzz/README.md` (`:68`) still lists the four of
            `vmx-guest` (`:77` on), `unnegotiated-kind-sent` (`:87`) and
            `dma-before-driver-ok` (`:88`) as open.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "35374-35377")

        DocMarkdown(#"""
        No row of §34.1 or §34.2 changes status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "35378-35378")

        DocMarkdown(#"""
        Folded at 9959 (DV-116 and GP-062; read, none of the guest runs
          made here), §34.1.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "35380-35381")

        DocMarkdown(#"""
        Devices row ("driver restart under load with fault injection"):
            the on-target case `device.restart-under-load` now exists
            (`conformance/check-device-restart-guest.sh`, registered at
            `conformance/Sources/HostSuites/Registry.swift:710`; the section
            19 entry of the same date says what it shows). It runs on aarch64
            only, on QEMU 8.0 or later, with the driver as an object of the
            guest image. The row's "DMA isolation (devices cannot reach
            unmapped memory)" has the case's fifth way (a descriptor outside
            the domain, reported by the SMMUv3) as new evidence beside
            `device.dma-isolation`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "35382-35391")

        DocMarkdown(#"""
        GPU row: the case and script names are unchanged
            (`device.ember-paravirtual-gpu`, `check-gpu-guest.sh`); what they
            build is now `tarwin-gpu/kmetal-driver`
            (`conformance/guest/build.sh:102`, `:103`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "35392-35395")

        DocMarkdown(#"""
        The host-suite registry has 275 entries, 101 of them scripts
            (counted by script at 9959). **Finding, the conformance
            package's owner's:** nine packages under `tessera-packages/tarwin`
            that have a test target are the `package:` of no entry:
            `drivers/usb-bluetooth`, `drivers/usb-typec`, `drivers/usb-video`,
            `libtessera/namespace-tests`, `tarboot/tests/SecureElement`,
            `tarwin-gpu/kmetal-driver`, `tarwin-gpu/kmetal-driver/tarwin-fence`,
            `tarwin-probe/probe-kernel` and `tarwin-trace/counters/session-kernel`.
            The two of `kmetal-driver` are the tests behind the GPU row's
            "KMetal presentation on the paravirtual GPU" on a host; they were
            outside `tarwin/` and outside the registry as `tessera-packages/ember`,
            and the move brought them under the tree the registry is meant to
            cover. Eight probe scripts are in no entry either:
            `tarwin-arch-aarch64/tests/KernelShadowStackProbe/run.sh`,
            `tarwin-arch-x64/tests/MachineCheckProbe/run.sh` (which
            `platform-tests.sh:36` does run), `tarwin-hv/tests/StageTwoHarness/run.sh`,
            the three `LargeRangeProbe` scripts of `tarwin-mm/ports/tests`
            and `UserTranslationsProbeRv64` and `UserTranslationsProbeX64`
            there. The x64 suites of AX-060 and AX-061 are covered by the
            package's entry (`platform.x64`, `:250`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "35396-35415")

        DocMarkdown(#"""
        No row of §34.1 or §34.2 changes status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "35416-35416")

        DocMarkdown(#"""
        At 10241 (the changes of 10211 and 10233):
            `tarwin-mm/memory-kernel` has a test target
            (`TarwinMemoryKernelTests`, three suites) and a
            `check-embedded.sh`, and neither is in an entry of the host-suite
            registry (`conformance/Sources/HostSuites/Registry.swift` has
            `memory.core`, `memory.hosted`, `memory.hosted-integration`,
            `memory.calls` and `memory.ports` and no entry whose package is
            `tarwin-mm/memory-kernel`; searched by name). One of its tests
            does not pass reliably (section 13). The hot-plug suites of 10211
            are in `tarwin-device`'s own test target. No row of §34.1 or
            §34.2 changes status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "35418-35428")

        DocMarkdown(#"""
        At 10557 (the changes of 10444 and 10471): the x64 and rv64
            kernel floating-point probes
            (`tarwin-arch-x64/tests/KernelFloatingPointProbe/run.sh`,
            `tarwin-arch-rv64/tests/KernelFloatingPointProbe/run.sh`) are in
            no entry of the host-suite registry; the aarch64 one is
            (`conformance/Sources/HostSuites/Registry.swift:1014`, searched
            by path). Their host tests and `ExceptionStackTests` are in the
            packages' own test targets, which the registry's `platform.x64`,
            `platform.rv64` and `platform.arch-hosted-machine` entries run. No row of §34.1 or §34.2 changes
            status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "35430-35439")

        DocMarkdown(#"""
        At 11219 (the changes of 11157, 11187, 11189 and 11199; read;
            only `TvmmTpmFuzzTests` run here, 3 passed with five TPM
            failures recorded as a known issue): the target evidence of sections
            20 and 28 now exists, and the registration gaps are explicit. The
            host-suite registry has 276 entries, 102 of them scripts after
            the change of 11263 (counted by script). Neither
            `conformance/check-storage-suite-guest.sh` nor
            `conformance/check-stop-guest.sh` is in an entry;
            `tarwin-arch-x64/tests/FiveLevelPagingProbe/run.sh` is now
            registered as `probe.x64.five-level-paging`
            (`conformance/Sources/HostSuites/Registry.swift:973`). The new fuzz target `tvmm-tpm` is
            registered with the fuzzer itself
            (`conformance/fuzz/Sources/FuzzTargets/Targets.swift:32`) and has
            the five open findings section 24 records (with two README rows
            stale after VM-061). The earlier sentence
            that no on-target Storage case exists is therefore out of date as
            to `storage.power-cut`, `storage.encryption` and `storage.qos`,
            but not as to a suite pass, real media or the reference-format
            case. No row of §34.1 or §34.2 changes status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "35441-35459")

        DocMarkdown(#"""
        At 11264 (DV-119, the change of 11232; read, not run): the
            Devices suite has an aarch64 target case
            `device.hotplug-removal` (`conformance/guest/Sources/GuestCases/DeviceHotPlug.swift`,
            `conformance/check-device-hotplug-guest.sh`): QEMU's PCIe root
            port behind the SMMUv3, virtio-blk functions added and removed by
            the monitor as the guest asks through the root port's Interrupt
            Line register, and surprise removal as a slot-power cut behind the
            controller. Interrupt-driven slot events and a driver process wait
            for the kernel image (DV-119). The script is not registered in the
            host-suite registry. The entries written into this file by the
            changes of 11221, 11241, 11244, 11250 and 11256 (MM-224, LD-146
            and LD-147, VM-060 and VM-061, IP-085, and the WorkInterval
            objects) were read against their sources in this round and stand.
            No row of §34.1 or §34.2 changes status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "35461-35474")

        DocMarkdown(#"""
        Folded at 11387 (QE-014 and the e2e change of 11354; read, the suite
          not run), §34.1's boot-chain evidence. `conformance/e2e/run.sh` now
          builds and boots from an executable-bit-preserving local copy of the
          tree (`snapshot-tree.sh`) rather than depending on workspace metadata.
          The recorded x64 rows are current evidence rather than the stale
          `no-kernel-entry-path` rows quoted above: x64 composes a partial kernel
          and reaches `kernel-entry` in the staged kernel and probe variants,
          stopping before `kernel-bootstrap` at the virtual stage, while both
          tarboot UEFI rows reach `boot-services` and stop before firmware
          admission because no emulated x64 CPU has CET shadow stacks. On an x64
          host offering KVM, QE-014 makes the staged boots default to the host
          processor, with `BOOT_X64_CPU` as the override. **Gaps:** the suite was
          not run in this round; aarch64 and rv64 still stop at their recorded
          partial-composition boundaries, and x64 secure hardware admission has
          never been observed. These are recorded boundaries, not passing
          conformance.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "35476-35491")

        DocMarkdown(#"""
        Folded at 12129 (the changes of 12020, 12043, 12071 and 12088; read,
          no probe or fuzz target run), §34.1's evidence inventory. The
          host-suite registry now names `probe.rv64.speculation-entry`
          (`conformance/Sources/HostSuites/Registry.swift:1280`); the hardening
          fuzz target's scope includes hostile CPU-mitigation tables
          (`conformance/fuzz/README.md:18`); the aarch64 MTE probe exercises tag
          primitives through tagged memory translations; and the e2e boundary
          table records aarch64 `shootdown-probe` as stopping before
          `firmware-start` with `kernel-composition-unbuildable`
          (`conformance/e2e/boundaries.tsv:34`). These are additions to the
          evidence inventory, not passing conformance rows. The kernel image,
          conformance guest, fuzz targets and every QEMU probe remain unrun in
          this round; QEMU here is 6.2 where several probes require newer CPU
          features or machine support.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "79")
            .docAttribute("audit-node-source-lines", "35493-35506")

        DocMarkdown(#"""
        Folded at 12537 (the changes of 12460, 12483, 12512 and 12530; registry
          and fuzz target read, no host suite or fuzz run), the section's registry
          coverage. The registry now holds 295 entries (115 script entries), up
          from 274/104 at 12438. The memory additions are in it: `fuzz.memory` is
          a regular fuzz suite with both required variants, `memory.kernel` is
          host-only, aarch64 user translations joins the MTE block behind the
          QEMU-version minimum, the rv64 user-translation and large-range-guards
          probes sit beside entropy in the speculation/entropy section, and x64's
          large-range-guards probes are in their architecture section
          (`conformance/Sources/HostSuites/Registry.swift:63`, `:312` to `:354`,
          `:1125` to `:1130`, `:1163` to `:1184`, `:1285` to `:1290`). The change
          of 12512 adds a machine check against two script names producing the
          same native image or boundary head (not merely the same probe name), so
          independently named but duplicate probes can no longer bypass wiring.
          The new `gpu-doorbells` fuzz target is also registered; FZ-035 records
          that it judges the doorbell decision, page-set construction and grant
          hook as total functions rather than depending on a crash oracle. Count
          regression holds: the x86 memory-protection and hosted
          system-call-fixture script suites still share one native image with
          `probe.x64.guarded-control-flow` (`Registry.swift:229` to `:276`,
          `:1023` to `:1043`), so generated schedule words can still silently
          drop every such probe. No count check or ordering validator exists.
          None of the added suites was run here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "80")
            .docAttribute("audit-node-source-lines", "35508-35530")

        DocMarkdown(#"""
        Folded at 12584 (the changes of 12541, 12564, 12576 and 12581; registry
          read, no suite run), the registry evidence. It now holds 317 entries
          (116 script entries) with no duplicated first name, against 295/115 at
          12537. The additions wire previously untracked subsystem test targets
          (USB class drivers, LibTessera namespace tests, secure-element boot
          tests, hosted kernel-port test targets, power/network wake,
          diagnostics/launch/work-interval system-call kernels and probe/counter
          kernels) into ordinary host suites, and 12564 adds the probe and
          observability kernel suites. The x64 CET bare-metal probe is now wired
          as `probe.x64.control-flow`. During the interval, 12541 and 12564
          transiently registered `probes.build`, `probes.kernel` and
          `trace.counter-kernel` twice; 12581 removed the duplicate entries, and
          the direct check above finds no duplicated first name at 12584. **Gaps
          unchanged:** duplicate-name hygiene is a registry fact, not target
          evidence; nothing here ran; and the generated-script-count regression
          recorded above still stands because the x86 memory-protection and
          system-call-fixture script suites continue to share one native image
          with `probe.x64.guarded-control-flow`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "81")
            .docAttribute("audit-node-source-lines", "35532-35549")

        DocMarkdown(#"""
        Folded at 12750 (the changes of 12660, 12663, 12702, 12731, 12747
          and 12749; registry/boundary files read, no suite run), §34.1's
          target evidence. `conformance/syscall-boundary.tsv` now records 70
          valid-index calls, five more than at 12654: `crashSetReporter`,
          `debugBreak`, `debugIsAttached`, `processCreate` and `processStart`
          joined the guest's covered rows. The x64 platform-stand-in extension
          is shared as `conformance/e2e/extend-x64-platform-standin.sh`; the
          `power-wakelocks` fuzz target is registered; the aarch64 LPA2 probe
          accepts a selectable QEMU; and QE-020 records the exact x64 UEFI
          slot-scenario boundary (tarboot's boot-path test kernel has no x64
          entry) rather than simulating it. **Gaps:** none of these target runs
          was executed here, the x64 slot scenario is explicitly not evidence of
          a real chain yet, and a boundary row is coverage evidence rather than
          a passing section suite. The generated-script-count regression and
          missing target composition evidence above stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "82")
            .docAttribute("audit-node-source-lines", "35551-35565")

        DocMarkdown(#"""
        Folded at 13079 (the changes of 13078 and 13079; files read, neither
          test nor fuzz target run), §34.1's negative-evidence inventory. FZ-038
          registers `image-paging` as a fuzz target with a named failure vocabulary
          for integrity geometry, acceptance and lifecycle disagreements, proof
          construction, sealed-object state and non-terminal object outcomes
          (`conformance/fuzz/Sources/ImageFuzz/ImagePagingFuzz.swift:22` to `:31`).
          The hosted PCI hot-plug tests now exercise discovery, ordinary arrival,
          attention-button release, no-command/no-link slots and power-fault
          surprise removal through `PciHotPlugSlot` and the hosted machine model
          (`tarwin-arch-hosted/kernel-ports/Tests/TarwinArchHostedDeviceTests/HotPlugTests.swift:85`
          to `:171`). **Gaps:** inventory entries and host tests are not target
          conformance passes; the reference-hardware suites and linked-kernel
          composition evidence remain absent, and nothing in this round changes
          the section's Gap status.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "83")
            .docAttribute("audit-node-source-lines", "35567-35580")

        DocMarkdown(#"""
        Folded at 13119 (the changes of 13114, 13117, 13118 and 13119; files
          read, nothing run), §34's evidence inventory. The direct-switch benchmark
          now includes repeated-round-trip scale and 16-versus-4,096 parked-receiver
          comparisons (`tarwin-ipc/tests/TarwinIPCTests/DirectSwitchBenchmarkTests.swift:264`
          to `:306`); hypervisor assignment has rollback coverage beside HV-032;
          the loader has a protection-plan mismatch rollback test; and the live
          panic probe exercises the same `TarwinWatchdogEntry` fixed symbols a
          composition links rather than a parallel watchdog implementation. These
          are stronger host/probe harnesses, not passing target conformance. None
          was run in this audit, no reference-hardware result exists, and the
          generated-suite and composition gaps already recorded stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "84")
            .docAttribute("audit-node-source-lines", "35582-35592")

        DocMarkdown(#"""
        Folded at 13138, 13139, 13162 and 13173 (harness and test evidence;
          only the last run here). The Secure Boot variable-store builder makes
          tarboot's UEFI QEMU evidence reproducible but was not executed. The two
          hosted PCI changes add power-fault recovery and real-state-machine
          surprise-removal coverage, also not executed here. The direct-switch
          scale benchmark was executed in this workspace with `nice -n 10 swift
          test -j 2 --filter DirectSwitchBenchmarkTests`: 4 tests passed;
          production parked-service scale was 4,131,625 ns per 500 round trips at
          16 unrelated receivers and 4,179,848 at 4,096, while the IPC state
          machine was 1,942,301 and 1,952,811 ns respectively. This is useful
          scale-invariance evidence under a shared debug host, but it is not a
          conformance-suite result and does not satisfy §16.4 rule 4's
          reference-device latency target or §34.1's on-target suite requirement.
          Section 34 remains Gap: no section's conformance suite passes on
          aarch64, x64 and rv64.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "85")
            .docAttribute("audit-node-source-lines", "35594-35608")

        DocMarkdown(#"""
        Folded at 13206, 13284 and 13306 (all read, none run), end-to-end
          harness reliability evidence for §34.1. `snapshot-tree.sh` can now copy
          a caller-named file or directory seed plus its package dependency closure
          rather than the whole boot tree; the soft-reboot, handoff and slot
          scenarios use those narrower seeds, including the non-package files their
          generators read. The QEMU version check is parameterized: guest-image
          boots still require 8.1, the composed-kernel machine requires 10.1,
          tarboot's raw aarch64 machine requires 8.2, and rv64 requires 10.1 for
          the documented processor features. These are harness correctness changes
          only; no end-to-end scenario was run here and no conformance row changes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "86")
            .docAttribute("audit-node-source-lines", "35610-35619")

        DocMarkdown(#"""
        Run here for the change of 13267: `nice -n 10 sh
          tarwin-sched/tests/X64SMPSchedulingProbe/run.sh` (run from
          `tessera-packages/tarwin`) exited 0 and printed
          `X64-SMP-SCHEDULING`. It therefore passed the probe's own host-disturbance
          protocol on four KVM CPUs, but the printed `host.stolen.ns=813512533`
          makes the timing numbers unsuitable as reference-device evidence. The
          target meter pipeline did produce samples (interactive wake p99
          3,012,709 ns over 58 samples, deadline release p999 23,789 ns over 33,
          within-process switch mean 109 ns over 473, no between-process sample).
          The same run printed 183 of 1,576 preemption-off windows over 20 µs and
          a longest window of 1,657,517 ns; because the host stole over 813 ms,
          these are diagnostic signals rather than proof or refutation of §12.9.
          Section 34 remains Gap: no section suite passes on aarch64, x64 and rv64.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "87")
            .docAttribute("audit-node-source-lines", "35620-35632")

        DocMarkdown(#"""
        Folded at 15123 (the conformance changes of 14611, 14672, 14745,
          14754 and 14762; read, nothing run), §34.1's negative and finite-suite
          evidence. `net-filter` and `net-filter-chain` are registered fuzz
          targets with the exact failure vocabularies recorded in section 21.
          Packetdrill Fast Open scripts now have semantic cookie coverage. The
          three native Storage cases write one strict, collection-bound
          `tarwin-storage-health` row before their raw observations; completion
          is split into `completed-passed`, `completed-failed`,
          `failed-incomplete` and `incomplete`, so a truncated transcript cannot
          pass (`conformance/guest/Sources/GuestCases/Storage.swift:528` to
          `:559`), the acceptance collector seals the behavior population
          (`conformance/Sources/Acceptance/Collect.swift:138` to `:142`), and
          `StorageHealth.swift` verifies exactly one behavior row against the
          collection, architecture and build. `CompositionConsistency` adds a
          bootless artifact-freshness oracle for direct kernel configurations:
          a composition that no longer builds contradicts a booted boundary, a
          composition that now builds makes an unbuildable boundary stale until
          QEMU establishes the new one, and the partial marker must follow the
          composition outcome (`conformance/e2e/Sources/BootChainEvidence/CompositionConsistency.swift:1`
          to `:64`; `check-composition-boundaries.sh`). **Gaps:** these are
          harness correctness improvements only; no fuzz target, packetdrill
          corpus, QEMU guest, storage case or composition check was run here,
          and no section suite passes on aarch64, x64 and rv64. Section 34
          remains Gap.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "88")
            .docAttribute("audit-node-source-lines", "35634-35657")

    }
}
