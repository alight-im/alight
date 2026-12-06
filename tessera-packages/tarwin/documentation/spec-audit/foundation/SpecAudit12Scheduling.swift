import DocKit

/// Specification audit for §12, Scheduling. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 17352–18263.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§12 Scheduling — Mechanism", path: "tarwin/spec-audit/foundation/12-scheduling")
enum SpecAudit12Scheduling {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 17352–18263. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "17352-18263")
            .docAttribute("audit-source-sha256", "78589c860e7c6db4de9b90db6231510c790659945293dd81f511852003e58e4c")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16175; read, not run), §12.11. A thread
          sleeping to a deadline keeps the instant its wake was owed; when the timer
          fires late inside slack the scheduler measures latency from that deadline,
          not from the later interrupt or dispatch point. Direct-operation deadlines
          remain ended by the operation owner. This tightens measurement semantics in
          the kernel scheduler composition but does not yet satisfy the section's
          target performance gates. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "17354-17360")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15910, 15957, 15978, 16010 and 16147; read,
          not run), §12.6 through §12.10. The kernel scheduler composition is now
          machine-wide and ownership-preserving: kernel threads are not named by a
          processor-local namespace (IM-058), shootdown evidence is read in the target
          processor's remote-call interrupt rather than deferred to a thread placement
          cannot pin (IM-059), and scheduler machines plus adapters are consumed as
          noncopyable values (TS-170). Preemption trace checking is incremental fixed
          per-CPU validation (TS-171). Energy placement classes compare normalized
          performance-state content rather than storage positions (EN-101), and
          board-indexed wake placement uses bounded unloaded probes plus a bounded
          rotating loaded-member sample (EN-102). Scheduler wake composition now passes
          through deep deadline centres. No SMP target acceptance or frequency hardware
          evidence is claimed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "17362-17374")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15794, TS-169; read, not run), §12.6
          and §12.7. Energy frequency coordination now represents a
          heterogeneous frequency domain truthfully: firmware performance-state
          tables are normalized without floating point, membership is persistent
          caller-pinned chain storage after a successful build, and utilization
          weights each member's execution window by that CPU's machine-reference
          capacity rather than counting a little and a big CPU alike. The exact
          numerator and denominator are accumulated in wide fixed-point form;
          unrepresentable input is refused rather than saturated into an
          energy-optimal-looking value
          (`tarwin-sched/energy/Sources/TarwinSchedEnergy/PerformanceStates.swift`).
          Host tests only; no kernel composition programs a frequency through
          it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "17376-17388")

        DocMarkdown(#"""
        Folded at 15580 (the change of 15570; read, not run), §12.6 evidence.
          The energy coordinator's composition tests now cover thermal-pressure
          ordering, escalation and recovery
          (`tarwin-sched/energy/Tests/TarwinSchedEnergyTests/EnergyCoordinatorTests.swift`).
          Test evidence only; no mechanism changed. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "17390-17394")

        DocMarkdown(#"""
        Folded at 15557 (the change of 15549; read, not run), §12.6 with
          §26.4. The kernel-composed scheduler itself now reacts to thermal
          pressure: a reaction step records what one pressure report did, the
          cluster's frequency ceiling read from the platform and the newer
          ceiling applied
          (`tarwin-sched/sched-kernel/Sources/TarwinSchedKernel/Clusters.swift:45`,
          `:169`), with benchmarks. This is the first thermal mechanism inside
          the kernel scheduler composition rather than a host-only package; the
          composition is still not reached from the linked kernel image's idle
          boot processor. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "17396-17405")

        DocMarkdown(#"""
        Folded at 15526 (the changes of 15413 and 15513; read, not run),
          §12.6 with §26.4. The new `tarwin-sched/energy` package joins the
          coordinated performance-state table of each frequency cluster, the
          cluster's frequency governor and the thermal runtime caps of every
          run queue in one `SchedulerEnergyCoordinator`
          (`tarwin-sched/energy/Sources/TarwinSchedEnergy/EnergyCoordinator.swift`):
          a thermal-pressure report is applied in section 26.4's protection
          order, frequency hardware first and the class restrictions installed
          whether or not firmware accepts the frequency request, and the
          Utility-to-performance placement-headroom rule of §12.6 is answered
          from the same report rather than a second copy of thermal state.
          15513 makes wake-placement ranking scale-independent with classed
          placement (`EnergyPlacementClasses.swift`) and scale benchmarks.
          Host-tested composition only; no scheduler of the linked kernel calls
          it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "17407-17421")

        DocMarkdown(#"""
        Folded at 15432 (the change of 15390; read, not run), §12.10 and
          §17.1. CPU accounting now has a fixed-storage exact-match binding:
          caller-pinned thread/process clocks are indexed by mixed kernel thread
          identity in a power-of-two bucket table, invalid geometry fails closed
          and dispatch lookup does not scan the maximum thread population
          (`tarwin-sched/Sources/TarwinSched/CPUAccountingDirectory.swift:12` to
          `:49`, `:278` to `:341`). No non-test production machine was found
          registering live clocks with `FixedCPUAccountingBinding`. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "17422-17430")

        DocMarkdown(#"""
        Folded at 14948 (the change of 14935, TS-158; read, not run):
          permanent removal from the scheduler is now the lazy-unit storage
          lifetime boundary — `SchedulerMachine.releaseExtendedVectors(thread:)`
          is called exactly once after queue removal, and after the final
          machine-frame transition when the removed thread was running;
          export/import migration is not removal and releases nothing, and the
          aarch64 and x64 ports forward the hook to the pinned-pool banks of
          TS-157. The first-use assignment of §12.8's lazy vector state now has
          its teardown half; the standing gap that no kernel composition runs the
          scheduler is unchanged. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "17432-17441")

        DocMarkdown(#"""
        Folded at 13808 (the change of 13734; read, not run), §12.11's
          measurement readout. `testTargetReportBenchmarkAtThreadLimit` and
          `testTargetAggregationBenchmarkAtThreadLimit`
          (`tarwin-sched/sched-kernel/tests/TarwinSchedKernelTests/KernelSchedulerBenchmarks.swift:481`
          to `:527`) now measure the per-processor report and whole-system
          aggregation with the scheduler populated to the section 32 thread limit,
          catching implementations that enumerate resident threads instead of
          reading fixed distributions. This strengthens scale evidence for the
          measurement surface; it is still host benchmark evidence, not a QEMU or
          reference-device pass. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "17444-17453")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13367, 13418, 13439, 13452, 13492, 13536
          and 13555; read, not run), §12.7, §12.9 and §12.10.
          `KernelScheduler.extendedVectorFirstUse` is the scheduler-kernel trap
          entry for lazy SVE/SME/AMX admission (TS-154), entered through the same
          scheduler catch-up rule as other thread operations; the SMP probe now
          exercises the lazy-unit mask across migration. AH-081 makes
          `TarwinArchHostedSched` a real `SchedulerMachine`/`SchedulerCounterSource`
          conformance target whose switch, lazy-unit and kernel floating-point
          bracket behaviour moves exact user state, and AH-082 connects the hosted
          cluster-frequency model and interrupt mask to the scheduler frequency and
          preemption-measurement ports. AA-076's `SMEStateProbe` enters the VHE host
          regime and round-trips exact streaming SVE/ZA/ZT0 state through the
          architecture save/restore assembly where SME2 exists, reporting an
          environmental boundary where it does not. **Gap:** no production
          architecture trap handler or linked kernel calls `extendedVectorFirstUse`;
          the evidence is host tests, embedded instantiation and probes. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "17455-17471")

        DocMarkdown(#"""
        TS-136, TS-137, §12.7, §12.8, §17.2 (composition): `tarwin-sched/sched-kernel`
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "17473-17487")

        DocMarkdown(#"""
        Read against its sources at 7531 (the entry above, written by the
          change of 7434); it stands, and its tests were run here
          (`KernelSchedulerTests`, 10 tests, and `KernelSchedulerBenchmarks`,
          4 tests, passed; `check-embedded.sh` was not run). No source outside
          `tarwin-sched/sched-kernel` names `TarwinSchedKernel`,
          `KernelScheduler` or `KernelSchedulerPlatform` (searched every
          `.swift` and `.sh` file of `tessera-packages`), so the only
          conformers of the platform are the two of its tests. What the module
          does not yet do of the sections it cites:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "17488-17496")

        DocMarkdown(#"""
        §12.8 ("and periodically within clusters"), closed by TS-140: the
            cluster pass of `Sources/TarwinSchedKernel/Clusters.swift`
            (`runClusterPassIfDue`, called from `interruptThreadWork`) runs one
            round of `balanceCluster` each period while a processor of the
            cluster has a thread waiting, carried by the timer of one running
            processor of the cluster. `testPeriodicBalancingEvensBusyProcessors`
            leaves two busy processors with three threads and one and sees them
            evened with no caller of `balance(cluster:)`.
            A round moves a thread to a loaded processor only when that
            narrows the difference between the two (TS-142).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "17497-17506")

        DocMarkdown(#"""
        §12.5 and §16.4 (scheduling-context donation, direct switch),
            closed by TS-143 and TS-144: `direct`
            (`Sources/TarwinSchedKernel/Donation.swift`) runs the thread states
            of a synchronous call on the caller's processor through
            `KernelDirectCPU`, whose operations have the shapes of the IPC
            boundary (`DirectSwitchCPU`), and reports a wait's deadline to
            `Platform.directWaitExpired`
            (`KernelDonationTests.testCallRunsTheServerOnTheCallersContextAndTheReplyReturnsIt`,
            `testAParkedReceiverLeavesAtItsDeadlineOrWhenCancelled`).
            `replyAndWait` (TS-147) is the boundary's reply that leaves the
            server parked for its next request
            (`SchedulerHeartTests.testReplyAndWaitLeavesTheServerParkedForTheNextCall`,
            `KernelDonationTests.testAServerThatRepliesAndWaitsServesTheNextCallWithoutRunningBetween`).
            What stands: no kernel in the tree declares the conformance and
            links `TarwinIPCKernel`'s `ServiceCallMachine` to it (the
            conformance has to map `BootstrapCPU.ReplyWait` to the boundary's
            `DirectSwitchReplyWait`). A receiver is served directly only by a
            caller on the processor it parked on (the receiver token of
            `BootstrapCPU` is bound to one run queue), which is the boundary's
            design: `TarwinIPCChannels` keeps its receivers per processor and
            queues a call from another processor.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "17507-17527")

        DocMarkdown(#"""
        §12.2 rule 3 (QoS propagation), closed by TS-145:
            `withPropagation` runs the one `WaitPropagation` graph under the
            scheduler lock and applies inherited classes to the run queue that
            holds each thread
            (`testAnOwnerRunsAtItsWaitersClassUntilTheWaitEnds`, on one and
            two processors). A removed thread's own wait ends with it. What
            stands: waits on a removed thread are left to their owner, and no
            owner of a wait in the tree
            (channel, mutex, wait-on-address, port) calls it yet.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "17528-17536")

        DocMarkdown(#"""
        §12.7 rule 2 (idle governor), closed by TS-139: `idle()` computes
            `idleGovernorPlan` from the deadline `settle` programmed and the
            resident classes and waits through
            `Platform.waitForInterrupt(plan:)`
            (`testIdleProcessorWaitsInTheStateTheGovernorChooses`). The state
            table and the latency each class tolerates are the platform's; no
            platform in the tree supplies real ones yet (the probes and the
            check instance take the defaults, an empty table).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "17537-17544")

        DocMarkdown(#"""
        §12.7 rule 1 (frequency per cluster), closed by TS-140: the same
            pass runs `runClusterFrequencyPass` for a cluster the platform
            announced with `reviewFrequency(clusterOf:)`, through the platform
            hooks `frequencyDomain`, `thermalCeilingHz`,
            `workIntervalDemandPpb` and `requestFrequency`, and stops once the
            frequency is at rest
            (`testClusterFrequencyFollowsLoadAndCeilingThenRests`, which also
            counts no timer interrupt on processors running one thread each).
            What stands: no platform in the tree implements the hooks over a
            real frequency driver, thermal zone or work-interval registry.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "17545-17554")

        DocMarkdown(#"""
        **§12.9** ("MUST NOT exceed 20 µs"): this is the first non-test
            source that puts a lock's hold through `PreemptionBudgetMonitor`
            (`lock`, `unlock` in `KernelScheduler.swift`), which narrows the
            composition gap recorded below. An exceeded window is counted
            (`disabledWindowsOverBudget`) and handed to
            `Platform.preemptionWindowClosed`, whose default does nothing
            (`testAWindowOverTheBoundIsCountedAndReported` stalls a host
            processor inside a window and sees the window counted and handed
            over with its length). Since TS-141 `interruptThreadWork` wakes
            at most `policy.timerBatch` due sleepers in one window and leaves
            the rest for the next interrupt
            (`testInterruptWorkDoesNotGrowWithTheSleepersDue`,
            `testSleepersDueTogetherAreAllWokenInBoundedInterrupts`,
            `testInterruptThreadWorkBenchmarkWithSleepersDue`). What stands:
            the window opens before the lock is taken, so it includes the
            wait for a lock every processor shares, and nothing measures the
            window in time on reference hardware.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "17555-17571")

        DocMarkdown(#"""
        §12.2: fairness and starvation bound
          `tarwin-sched/Sources/TarwinSched/BootstrapCPU.swift:124`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "17572-17573")

        DocMarkdown(#"""
        §12.3: 90% admission `Reservation.swift:8`. §12.4: `WorkInterval.swift:4`.
          §12.2 rule 2: priority −16 to +15 and slice 1 to 20 ms, default 3 ms,
          `Dispatch.swift:95`, `BootstrapCPU.swift:600`. §12.3 rule 2: an exhausted
          budget runs as `UserInteractive` `Dispatch.swift:33`. §12.6 rule 2:
          `Placement.swift:43`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "17574-17578")

        DocMarkdown(#"""
        **Gap, §12.3 rule 3** ("a job's policy can cap the total budget its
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "17579-17593")

        DocMarkdown(#"""
        **Gap, §12.9** ("Preemption is disabled only while a spinlock is held and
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "17594-17609")

        DocMarkdown(#"""
        §12.5: donation in `tarwin-sched` and `tarwin-ipc`. §12.6:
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "17610-17679")

        DocMarkdown(#"""
        §25.8 core scheduling: sibling run queues share
          `tarwin-sched/Sources/TarwinSched/CoreIsolation.swift:22` and apply
          "same job or idle" at selection (`BootstrapCPU.admitToCore`, TS-101);
          wake placement prefers a same-job core (`Placement.swift:38`).
          `tarwin-sched/Sources/TarwinSched/CoreTopology.swift:71` attaches the
          sibling queues of every multithreaded core of a leaking model from the
          firmware topology and the hardening decision, and settles one core per
          scheduler operation (TS-102).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "17680-17687")

        DocMarkdown(#"""
        §8.3 kernel stack: the run queue is initialized and borrowed in place
          (TS-107); `tarwin-sched/tests/bootstrap-stack.sh` holds every function
          of the module to a 4 KiB static frame on the three ISAs. It measures
          frames, not the depth of a call chain.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "17688-17691")

        DocMarkdown(#"""
        §12.11: the scheduler measures its own side (TS-125). A run queue stamps
          a wake-up (`BootstrapCPU.wake(_:now:owedAt:)`, `takePendingWake`), the
          heart reports it when the thread first runs
          (`SchedulerMachine.schedulerMeasure`, `SchedulerHeart.performSwitch`),
          and `tarwin-sched/Sources/TarwinSched/TargetMeter.swift` turns the
          reports into the table's figures: `SchedulerTargetMachine` wraps a
          machine, `SchedulerTargetMeter.report()` answers the 99th and 99.9th
          percentiles and the switch means, `misses(of: .specified)` the verdict.
          Tests: `TargetMeterTests`. The uniprocessor probes run under it and
          print `meter.*` figures over every wake-up of the run.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "17692-17701")

        DocMarkdown(#"""
        Gaps: §12.11 targets are unmet as far as anyone knows: no run on the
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "17702-17717")

        DocMarkdown(#"""
        Re-read clause by clause at 2524 against `tarwin-sched/Sources/TarwinSched/`.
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "17719-17750")

        DocMarkdown(#"""
        At 2594 (AH-031, landed at 2588), §12.6 rule 1, §12.7 rule 1 and §26.4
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "17751-17769")

        DocMarkdown(#"""
        At 2636 (TS-121), §12.6 rule 1, §12.7 rule 1 and §26.4 rule 1: the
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "17770-17790")

        DocMarkdown(#"""
        At 2674 (TS-122), §8.3 against §12.6: the coordinator is some 57 KiB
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "17791-17804")

        DocMarkdown(#"""
        At 2718, §8.3: closed. `tests/StackFrames.swift` now also instantiates
          wake placement (`wake`), idle pull (`pullIntoIdleCPU`), periodic
          balance (`balanceCluster`) and the thread operations (`createDeadline`,
          `reclassifyDeadline`, `reclassify`, `removeThread`) over caller-owned
          environments and ledger, and `tests/bootstrap-stack.sh` fails when any of
          the six entries is missing from the measurement. Largest static frame of
          the module and these specializations: 2,256 bytes on aarch64 and rv64,
          2,016 on x64. It still measures frames, not the depth of a call chain.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "17805-17812")

        DocMarkdown(#"""
        At 2719 (TS-123), §12.7 rule 1 and §26.4 rule 1: a thermal zone caps a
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "17813-17829")

        DocMarkdown(#"""
        After 2721 (TS-124), §26.4 rule 1 and §12.1: the class caps reach every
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "17830-17844")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 3778. No gap closed.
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "17845-17855")

        DocMarkdown(#"""
        **The compositions.** The linked kernel compiles `TarwinSched` and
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
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "17856-17872")

        DocMarkdown(#"""
        **§12.1 and §12.3, the calls.** `Thread.setQos` and
            `Thread.setRealtime` check the job's ceiling and the entitlement
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/ThreadSpace.swift:293`)
            and then reach the scheduler through `CallMachine.apply(_:toThread:of:)`
            (`CallMachine.swift:128`). `CallMachine` has no conformer outside
            tests and two probes, and both probes answer `.unsupported`
            (`libtessera/Tests/TargetProbe/Kernel.swift:227`,
            `tarwin-syscall/tests/UserTrapProbe/Kernel.swift:174`). So on no
            target does a call change a thread's class or admit a reservation.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "17873-17881")

        DocMarkdown(#"""
        **No caller** outside `tarwin-sched` for: `SchedulerSMPCoordinator`,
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
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "17882-17899")

        DocMarkdown(#"""
        **§12.4.** The one `WorkInterval` outside the scheduler is the
            presentation queue's (`tarwin-gpu/Sources/TarwinGPU/Presentation.swift:33`,
            `:51`), and `PresentationQueue` has no caller outside `tarwin-gpu`.
            No call creates a `WorkInterval` or declares an interval (open
            question 26).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "17900-17904")

        DocMarkdown(#"""
        **§12.2 rule 2.** Creation takes a priority and a slice and refuses
            values out of range; every caller outside tests leaves the defaults
            (0 and 3 ms), and no call sets either (open question 26).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "17905-17907")

        DocMarkdown(#"""
        **§12.2 rule 3 and §12.5.** `SchedulerHeart.propagateQoS`
            (`SchedulerHeart.swift:733`) is named by `TarwinWaitDonation` in a
            comment only; `WaitDonation`, `ActiveServiceCalls` and
            `BlockingChannelCall` have no caller outside their own packages
            (sections 15 and 16 record the same from their side).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "17908-17912")

        DocMarkdown(#"""
        **§12.10 rule 1** ("Kernel code outside `@KernelFloatingPoint` is
            compiled without floating-point registers."): not so for the linked
            kernel. Its build passes no general-registers-only option, and the
            aarch64 image built here has 26 compiled Swift functions that use
            vector registers with no bracket (section 8, the gap of 3778, has
            the evidence). **Gap.**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "17913-17918")

        DocMarkdown(#"""
        **§12.10 rule 3** ("a thread's switch mask contains only units it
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
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "17919-17955")

        DocMarkdown(#"""
        Folded at 4111 (AC-036, the change of 4029; read, not run), §12.9:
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
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "17956-17969")

        DocMarkdown(#"""
        §12 in the linked kernel at 5274 (IM-026 to IM-032, the change of
          request #5675; read at 5284, the image not rebuilt to completion here:
          see Overall 1). This replaces, for the linked kernel, "no source of
          `TarwinKernel` imports either" of the 3778 re-read:
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift`
          imports `TarwinSched`, `TarwinTime` and `TarwinBootstrap` and runs the
          boot processor's run queue after the memory stage (`startScheduler`,
          `:246`, called at `Bootstrap.swift:299`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "17970-17977")

        DocMarkdown(#"""
        What runs. One `BootCPU`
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
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "17978-17989")

        DocMarkdown(#"""
        **§12.9 ("The kernel is fully preemptible."), first evidence in a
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
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "17990-18003")

        DocMarkdown(#"""
        §12.7 rule 2 ("The kernel is tickless when a CPU is idle and when it
            runs one thread."): the comparator is programmed only from the
            queue's decision and is stopped in the interrupt handler
            (`archSetTimer(nil)`, `:196`), so with the idle thread alone no
            timer is armed. Whether a lone runnable thread gets no slice end is
            `BootstrapCPU`'s decision (`sliceCounter` nil), recorded for the
            package in §17; it was not observed on the image here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "18004-18010")

        DocMarkdown(#"""
        **Gaps that remain, all of §12 beyond one processor's queue:**
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "18011-18011")

        DocMarkdown(#"""
        The queue is the single-processor bootstrap queue: the README
              says so (`README.md:92` to `:95`), `composedProcessorCount` is 1
              (`MemoryStage.swift:61`) and no secondary processor is started
              (§6.7). `SchedulerHeart`, `SchedulerSMPCoordinator`, placement,
              balancing, the capacity and energy models, the frequency and idle
              governors, reservations, work intervals and donation (§12.3 to
              §12.8) are still called by no kernel composition: the "No caller"
              list of 3778 stands.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "18012-18019")

        DocMarkdown(#"""
        Every thread is created at `SchedClass.normal` (`BootCPU.start`,
              `BootCPU.swift:17`; the probe's `.add(context:qos:)`,
              `Scheduler.swift:301`), with the default priority and slice. No
              thread of another class exists, so §12.1's precedence between
              classes, §12.2 rule 1's starvation bounds and rule 3's propagation
              are not exercised on the image; and there are no user threads.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "18020-18025")

        DocMarkdown(#"""
        §12.7 rule 2 ("The idle governor chooses CPU idle states"): the
              idle thread executes the wait instruction and nothing else
              (`archWaitForInterrupt`); §26 has the same gap from the power side.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "18026-18028")

        DocMarkdown(#"""
        §12.9's bound ("MUST NOT exceed 20 µs"): the stage masks
              interrupts around every queue operation with the architecture's
              plain mask (`archMaskInterrupts`), not `PreemptionAccountedMask`,
              so no window is measured. The gap of §12.9 above stands.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "18029-18032")

        DocMarkdown(#"""
        §12.10: contexts are switched whole by the architecture package's
              switch (`archSwitch`); no lazy vector state is involved and the
              rule 1 and rule 3 gaps of 3778 stand.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "18033-18035")

        DocMarkdown(#"""
        A thread cannot end: an entry that returns is a panic
              (`kernelThreadExit`, `Bootstrap.swift:315`), and a stack, context
              or thread slot is never freed. With eight slots and no exit this
              is bootstrap storage, not the thread lifecycle of §11.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "18036-18039")

        DocMarkdown(#"""
        Status stays Mechanism: the status word's "no linked kernel runs
            them on a target" is now false for the one-processor queue and
            preemption and true for every other rule of the section.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "18040-18042")

        DocMarkdown(#"""
        Read at 9418: the three items above closed by TS-139 to TS-142
          (written by the change of 9302) were compared with their sources and
          stand: `runClusterPassIfDue` and the call of
          `runClusterFrequencyPass` are in
          `tarwin-sched/sched-kernel/Sources/TarwinSchedKernel/Clusters.swift`
          (`:155` for the latter), `waitForInterrupt(plan:)` and `timerBatch`
          in `Platform.swift` and `KernelScheduler.swift`, and the five tests
          named exist. `KernelSchedulerPlatform` is still named by no source
          outside `tarwin-sched/sched-kernel`, so "no platform in the tree
          supplies real ones" holds. Not run here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "18043-18052")

        DocMarkdown(#"""
        Re-read clause by clause, caller by caller, at 10588 (round 66; last
          re-read at 3778). `tarwin-sched` itself has not changed since the
          change of 9302: its newest decision is TS-142. Each symbol of the
          3778 "No caller" list, and those added since, was searched for again
          in the sources of every package and of `tessera/build`, outside
          tests, fuzz targets, probes, the conformance guest and
          `tarwin-sched`. Run here, filtered, all passing: `tarwin-sched`
          `BootstrapTests|JobReservationTests|PreemptionAccountingTests|WorkIntervalTests|SMPWakePlacementTests|LazyExtendedVectorTests|TargetMeterTests`
          (77 tests) and `tarwin-sched/sched-kernel` `KernelSchedulerTests`
          (14 tests). Not run: the scheduling probes under QEMU,
          `check-embedded.sh`, `bootstrap-stack.sh`, the kernel image and the
          conformance guest. The status stays Mechanism.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "18053-18064")

        DocMarkdown(#"""
        **The "No caller" list of 3778 stands whole.** No source outside
            `tarwin-sched` names `SchedulerSMPCoordinator`,
            `SchedulerPlacementBoard`, `SchedulerCoreTopology`, `selectWakeCPU`,
            `cpuEligible`, `balanceCluster`, `pullIntoIdleCPU`, `canAdmit`,
            `createDeadline`, `JobReservationLedger`, `DeadlineClusterLedger`,
            `selectFrequency`, `selectIdleState`, `idleGovernorPlan`,
            `ClusterFrequencyControl`, `runClusterFrequencyPass`,
            `applyThermalThrottle`, the three `buildCPU…Model` functions,
            `PreemptionAccountedMask`, `PreemptionBudgetMonitor`,
            `SchedulerTargetMeter`, `enterKernelFloatingPoint`,
            `leaveKernelFloatingPoint`, `LazyExtendedVectorState`,
            `extendedVectorFirstUse`, `LazyVectorMachine`, the three
            work-interval functions, `KernelSchedulerPlatform` or
            `TarwinSchedKernel`. `reclassifyDeadline` still has the hosted
            kernel's one caller with the constants
            `jobUsedPpb: 0, jobLimitPpb: 1_000_000_000, entitled: true`
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Scheduling.swift:71`,
            `:77`). So §12.3 to §12.8, the measurement of §12.9, §12.10 rules
            2 and 3 and §12.11 are run by no kernel composition, as before.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "18065-18083")

        DocMarkdown(#"""
        **`SchedulerMachine`.** Its conformers outside tests, probes and
            the guest are the hosted machine's (`tarwin-sched/hosted`), the
            hosted kernel's `HostedSchedulerMachine`
            (`Scheduling.swift:154`) and two wrappers over another machine:
            `CPUAccountingMachine` and, new since 3778, `EnergyAccountingMachine`
            (`tarwin-power/Sources/TarwinPower/EnergyAccountingMachine.swift:35`,
            section 26). No architecture package conforms a machine, although
            AA-063, AX-062 and AR-067 each say what a `SchedulerMachine`
            forwards to their kernel floating-point lane. The hosted kernel's
            machine still has `save`, `restore` and `enterIdle` only, and the
            protocol still requires `saveUserFPForKernel`,
            `restoreUserFPForKernel`, `endCPUAccounting` and
            `beginCPUAccounting` with no default
            (`tarwin-sched/Sources/TarwinSched/SchedulerHeart.swift:24`, `:30`,
            `:49`, `:54`; the extension at `:101` defaults six other
            requirements), so the build failure of 3778 stands by reading. The
            hosted kernel was not built here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "18084-18100")

        DocMarkdown(#"""
        **§12.1 and §12.3, the calls.** `Thread.setQos` and
            `Thread.setRealtime` still end in `CallMachine.apply(_:toThread:of:)`
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/ThreadSpace.swift:382`,
            `CallMachine.swift:138`). `CallMachine` now has many refinements
            (`ThreadControlMachine`, which adds §12's `yield`, and one per
            kernel space) and still no conformer outside tests, the two probes
            and the conformance guest. Both probes answer `.unsupported`
            (`libtessera/Tests/TargetProbe/Kernel.swift:278`,
            `tarwin-syscall/tests/UserTrapProbe/Kernel.swift:175`); the guest's
            machine records the policy and compares a realtime request with a
            capacity of its own
            (`conformance/guest/Sources/GuestCases/Syscalls.swift:555`), which
            is not `canAdmit`. On no target does a call change a thread's
            class in a run queue or admit a reservation.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "18101-18114")

        DocMarkdown(#"""
        **§12.2 rule 3 and §12.5.** `DonationScheduler`
            (`tarwin-syscall/wait-donation/Sources/TarwinWaitDonation/WaitDonation.swift:12`)
            is the boundary the donation graph lends through; outside tests
            and one probe its only conformer is `FenceLending`
            (`tarwin-gpu/gpu-donation/Sources/TarwinGPUDonation/FenceDonation.swift:513`),
            which wraps another one. `ActiveServiceCalls` and
            `BlockingChannelCall` are now used by `tarwin-ipc/kernel`
            (`KernelServiceSpace.swift`, `KernelServiceContext.swift`; section
            16), which narrows "no caller outside their own packages" to "no
            kernel composition": `SchedulerHeart.propagateQoS` is still named
            only in the comment at `WaitDonation.swift:18`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "18115-18125")

        DocMarkdown(#"""
        **§12.3 rule 3.** `JobLimits`
            (`tarwin-object/Sources/TarwinObject/JobTree.swift`) still has no
            cap on reserved budget; the field stays
            `JobPolicy.realtimeLimitPpb`
            (`tarwin-task/Sources/TarwinTaskCore/JobContract.swift:21`). The
            gap stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "18126-18131")

        DocMarkdown(#"""
        **§12.4 and §12.2 rule 2.** The one `WorkInterval` outside the
            scheduler is still the presentation queue's
            (`tarwin-gpu/Sources/TarwinGPU/Presentation.swift`). LibTessera's
            thread calls and `tarwin-syscall/extensions.txt` still have no
            call for a work interval, a relative priority or a slice: open
            question 26 stands.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "18132-18137")

        DocMarkdown(#"""
        **§12.9.** No source outside `tarwin-sched` and the guest case
            (`conformance/guest/Sources/GuestCases/PreemptionBound.swift`)
            names `PreemptionWindow`, so no trace event carries one and "the
            continuous-integration tracing checks this" still has no subject.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "18138-18141")

        DocMarkdown(#"""
        **§12.10 rule 1** ("Kernel code outside `@KernelFloatingPoint` is
            compiled without floating-point registers."): the **Gap** the 3778
            re-read wrote here is out of date. The linked kernel's modules are
            compiled for general-purpose registers on the three architectures
            (`tessera/build/tarwin-kernel/build-kernel.sh:48`, `:62`, `:77`;
            AA-061; section 8, the entries of 7069 and 8396). What this round
            found instead: the check of the whole link runs on aarch64 only
            (`build-kernel.sh:395`, `if [ "$arch" = aarch64 ]`), where AX-058
            and AR-066 say the build runs it on x64 and rv64 too. Section 8
            has the finding. On x64 and rv64 the sentence is held by the
            compiler options alone.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "18142-18152")

        DocMarkdown(#"""
        **The linked kernel** (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift`,
            445 lines; read whole). The entry of 5274 stands with these
            differences. Citations moved: `kernelThreadLimit` `:36`,
            `reschedule` `:186`, `timerInterrupt` `:266`, `runThreadWork`
            `:276`, `startScheduler` `:321`, the idle loop `:365`,
            `preemptionProbe` `:423`; `composedProcessorCount` is
            `MemoryStage.swift:68`; the README's statement is `README.md:112`
            to `:115` ("the run queue is the single-processor bootstrap queue,
            not the SMP scheduler"). New since 5274, none of it recorded in
            this section before:
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "18153-18162")

        DocMarkdown(#"""
        Timed and untimed sleep of a kernel thread:
              `sleepRunningThread(nanoseconds:)` (`:237`), `sleepRunningThread()`
              (`:252`) and `wakeKernelThread` (`:258`). `reschedule` makes the
              threads whose sleep ended ready and folds the earliest pending
              one into the comparator through `TimerWakePlan` (`:193` to
              `:216`), so the timer is armed for a slice end or a sleep and
              for nothing else (§12.7 rule 2, "tickless when a CPU is idle").
              The wake times are an array of eight scanned on a reschedule
              that has a sleeper, not `tarwin-time`'s timer queue. Their one
              user is the heap's quarantine thread (`HeapStage.swift:232`,
              `:250`, `:269`, `:273`; IM-034; section 14).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "18163-18173")

        DocMarkdown(#"""
        A second standing thread: the startup thread creates the
              quarantine thread at `SchedClass.normal` (`:383`). With the
              probe's thread that is three of eight slots besides the idle
              thread, all of one class.
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "18174-18177")

        DocMarkdown(#"""
        Each switch is traced (`traceContextSwitch`, `:229`) and each
              timer interrupt too (`:267`, `:271`; section 28).
        """#)
            .docListItem(level: 3)
            .docAttribute("audit-list-level", "2")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "18178-18179")

        DocMarkdown(#"""
        The gaps of 5274 stand as written: one processor, one class, no
        user thread, no idle state chosen, the plain interrupt mask, no
        lazy vector state, and a thread that cannot end.
        """#)
            .docAttribute("audit-continuation-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "18180-18182")

        DocMarkdown(#"""
        Folded at 13119 (IM-048, the change of 13099; read, not booted), §12.7's
          idle behavior. The scheduler adopts the memory-stage transition context
          as the boot processor's idle-thread context rather than initializing a
          second context for a thread already running
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Scheduler.swift:552`
          to `:558`); the first switch away fills every resumable field, so no
          fictitious frame or ordinary store is written into live shadow memory.
          The idle loop unmasks interrupts and waits for interrupt, with a wake
          switching at trap exit before the loop runs again (`:569` to `:576`).
          **Gaps:** frequency selection, idle-state prediction and QoS wake-latency
          policy are still not evidenced here, and the boot behavior has no target
          run in this round. §12 stays Mechanism for scheduling generally, but its
          idle-policy targets remain unproven.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "18184-18196")

        DocMarkdown(#"""
        Folded at 13161 (TS-152, the change of 13161; read, tests not run),
          §12.11's measurement export. `KernelSchedulerPlatform.targetMeter(on:)`
          (`tarwin-sched/sched-kernel/Sources/TarwinSchedKernel/Platform.swift:183`
          to `:187`) lets a composition expose the per-processor meter written by
          `SchedulerTargetMachine`; `collectTargetMeasures` and `targetReport`
          (`Measurements.swift:3` to `:56`) read one processor or fold every meter
          into caller-pinned aggregate storage, in locked and unlocked forms.
          `MeasurementsTests.swift:19` to `:58` exercises per-processor and
          aggregate reads in the host world. **Gaps:** the platform default still
          answers nil (`Platform.swift:224`), no non-test platform implements the
          hook and no kernel composition calls the readout (searched at 13194);
          the §12.11 targets remain unmeasured on reference devices. Status
          unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "18198-18210")

        DocMarkdown(#"""
        Folded at 13202 (LT-056, the change of 13202; read, tests not run),
          §12.4's owner interface to work intervals. `LibTesseraNative` now has
          thin typed methods for create, join, leave, begin and complete
          (`libtessera/Sources/LibTesseraNative/WorkIntervals.swift:15` to `:54`),
          and `ObjectKernelTests.workIntervalCallsReachTheKernelObjectOwner`
          (`Tests/LibTesseraNativeTests/ObjectKernelTests.swift:860` to `:898`)
          drives them through the production `WorkIntervalCalls` decoder and
          `KernelWorkIntervalSpace` on the three argument-passing ports. This
          supersedes the implementation-absence half of the older entries and open
          question 26 that said no call could create or use a work interval.
          **Gaps:** no production train service or application calls these methods
          (searched at 13327), no linked kernel constructs
          `KernelWorkIntervalSpace`, and the relative-priority/requested-slice half
          of open question 26 remains without a call. The methods are train-private
          implementation surface; `LibTessera.md` was not amended in this interval.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "18212-18226")

        DocMarkdown(#"""
        Folded at 13267 (TS-153, the change of 13267; read and the x64 probe run
          here), §12.11's first on-target measurement composition. The shared SMP
          probe now pins one `SchedulerTargetMeter` per processor plus an aggregate
          (`tarwin-sched/tests/SMPSchedulingProbe/Scenario.swift:267` to `:302`),
          wraps its run-queue machine in `SchedulerTargetMachine`, and folds the
          meters through `collectTargetMeasuresLocked` at the end (`:847` to
          `:875`). The x64 run in this workspace exited 0 on four KVM CPUs and
          printed meter samples, proving the machine wrapper, platform hook and
          locked aggregation under the production scheduler. It is not target
          conformance: the run's time is host time, it printed
          `host.stolen.ns=813512533`, and the figures are reported rather than
          enforced. In that disturbed run interactive wake p99 was 3,012,709 ns,
          deadline release p999 23,789 ns and within-process switch mean 109 ns;
          the first two cannot be read as implementation misses because host
          preemption inflates them, but they are equally not evidence of the
          section's ≤50 µs and ≤20 µs targets. No reference-device run and no
          production kernel composition exists. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "18227-18243")

        DocMarkdown(#"""
        Folded at 15123 (TS-157, the change of 14598; read, tests not run),
          §12.10 rule 3's storage behind lazy vector state. `LazyVectorAreaPlan`
          lays out aligned fixed slots in caller-pinned memory
          (`tarwin-sched/ports/Sources/TarwinSchedPorts/LazyVectorAreas.swift:9`
          to `:62`); `LazyVectorUnitBank` keeps its whole-bank state in pinned
          storage, assigns a distinct slot only at `prepareArea` first use,
          makes the context-switch `area` lookup allocation-free, clears recycled
          memory, fails closed at capacity and releases exactly at thread
          teardown (`:101` to `:351`); `LazyVectorAreas` composes the independent
          SVE, SME and AMX banks (`:355` onward). The aarch64 and x64 ports now
          forward permanent thread removal to those banks
          (`ArmLazyVectors.swift:298` to `:303`; `X64LazyTiles.swift:140` to
          `:145`). `LazyVectorAreaTests` covers alignment, corrupt backing,
          capacity, high and interleaved thread koids, exact lifetime indexing
          and zeroing before reuse. **Gaps:** outside tests no kernel composition
          constructs these banks or calls the release hook, the storage capacity
          is a composition input rather than a target-proven limit, and the
          linked-kernel lazy-vector/composition gaps of the section stand.
          Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "18245-18263")
    }
}
