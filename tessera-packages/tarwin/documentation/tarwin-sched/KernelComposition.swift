import DocKit

/// Conceptual contract for the scheduler kernel composition and the hosted
/// composition that exercises it during development.
@DocPage(title: "Tarwin scheduler kernel composition", path: "tarwin/sched/kernel")
enum TarwinSchedulerKernelComposition {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        `TarwinSchedKernel` is the composition boundary between the portable scheduler and a concrete kernel. It is generic over `KernelSchedulerPlatform`; the platform supplies the counter, interrupt mask, processor identity, wake programming, context switch, reschedule interrupt, spin hint, idle entry, frequency and thermal facts, exact wake-energy evaluation, thread records, placement facts, timer objects, deep-timer lanes, CPU accounting, process-energy accounting, target meters and direct-wait completion. Nothing in the scheduler guesses those facts.
        """#)

        DocText(#"""
        Composition memory is laid out once. Every processor receives a `SchedulerHeart`, a one-shot timer queue, placement environment, utilization sample slot and machine boundary; the machine receives a placement board, SMP coordinator, deadline-cluster ledger, core topology, cluster records and a fixed wait-propagation graph. Storage sizing is exact and overflow-checked. A composition that cannot represent its processor count, thread capacity, timer capacity, wait-edge capacity or topology fails before any thread exists.
        """#)

        DocText("Serialization and preemption").docHeading(1).tocID("serialization-and-preemption")

        DocText(#"""
        The single scheduler lock is more than a data-structure lock: it is the machine-frame ownership protocol. Interrupts are masked before it is taken, the preemption window opens before lock acquisition work, and the lock remains held across a selected switch. Because a remote processor can still be executing a thread its queue no longer has running, entry first settles the current processor until the machine and queue agree. A removed thread resuming is a kernel fault, not a retryable race.

        The embedded thread record's residency is queue truth, not merely object existence. An owner embeds the record before admission, so it starts at the not-resident sentinel rather than at processor zero; a successful create or migration publishes the exact processor, and successful removal returns the record to not-resident even while the owning object remains alive for teardown. Residency queries therefore cannot confuse a never-admitted or removed thread with a real resident of CPU zero.
        """#)

        DocText(#"""
        The section 12.9 preemption bound is measured at the real composition boundary. The monitor distinguishes spin-lock holds and per-CPU critical sections, preserves the outermost masked window across nested entry, counts over-budget windows and reports the exact window to the platform. Interrupt batching is bounded: due sleepers and timer objects are drained in fixed batches, with the remainder carried by the next programmed wake rather than expanding one interrupt with machine population.
        """#)

        DocText("Time and timers").docHeading(1).tocID("time-and-timers")

        DocText(#"""
        Scheduler wakes combine run-queue slice ends, thread sleep deadlines, cluster frequency or balancing passes and timer-object work. Legacy platforms fold these into one comparator deadline. Deep timekeeping compositions instead publish the scheduler as a distinct deadline-center source and preserve per-source evidence, cancellation, remote reprogramming and uncertain wake semantics. A wake that cannot be represented is reported as unavailable or refused; the scheduler does not silently round it into a different deadline.
        """#)

        DocText(#"""
        Sleeping threads keep the deadline they were owed. When an interrupt fires late inside slack, section 12.11 latency is measured from the original owed instant rather than the later interrupt or dispatch point. Direct-operation deadlines are ended by the operation owner, because only that owner knows whether the wait completed, timed out, was cancelled or must be withdrawn.
        """#)

        DocText(#"""
        Idle entry has the same evidence discipline. Before migration pulling or the run-queue scan decides that a processor has no work, `prepareIdleWait(on:)` lets the platform take a bounded architecture-private wake observation. x64 MONITOR/MWAIT is the motivating case: its expected wake-word value is correct only if read before that decision. The hook is not a second scheduler scan, allocation point or blocking operation; deep idle still occurs only after the scheduler lock is released.
        """#)

        DocText("Exact energy placement").docHeading(1).tocID("exact-energy-placement")

        DocText(#"""
        Wake, periodic-balancing and offline-evacuation calls pass the platform's `wakeEnergyEvaluation` hook into the SMP coordinator. The hook evaluates one CPU representative for one demand under the present thermal ceiling and returns exact machine-wide capacity and model cost. The coordinator ranks capacity adequacy before energy exactly as section 12.6 requires, refuses internally inconsistent evidence for that placement class and falls back to the boot capacity/energy summary only when the hook reports that the CPU is unmodelled. Boot-pinned normalized tables remain in caller-owned memory through `EnergyWakeEvaluationTable`; no evaluation allocates in the scheduler lock.
        """#)

        DocText(#"""
        Placement-class identity includes the boot-computed energy class as well as ISA, capacity, static energy, efficiency and sibling isolation. Two CPUs with equal static summaries but different normalized table content therefore cannot be hidden behind one representative. This is the correctness condition that makes representative evaluation exact rather than a sampling heuristic.
        """#)

        DocText(#"""
        `KernelEnergyBootComposition` is the fail-closed boot form of that condition. It validates the wake/frequency tables and exact classification before writing finished scheduler CPU descriptions, and `KernelEnergyPlacementClasses` publishes only nonzero identifiers derived from record-by-record normalized table equality. The hosted adapter uses the same classifier rather than a host-only approximation, while still treating its generated operating points as development evidence rather than firmware truth. A platform that intentionally has no energy evaluation leaves the class zero; a platform that composes evaluation may not mix that absence marker with partial evidence.
        """#)

        DocText(#"""
        Thermal placement headroom is derived inside the kernel composition rather than copied from a platform boolean. The environment starts negative and becomes positive only when frequency hardware has accepted a point whose effective time has arrived, that point remains inside the present ceiling, the ceiling leaves the domain's whole operating range available, no thermal runtime cap is active and the platform's independent thermal evidence is also positive. A missing frequency table, pending transition, hardware refusal above the ceiling, lowered ceiling or active class cap publishes no headroom. `setThermalHeadroom` records the platform's independent evidence and republishes the conjunction; it cannot override missing frequency-enforcement proof. This is the exact section 12.6 guard for discretionary Utility use of idle performance cores.
        """#)

        DocText("Exact frequency accounting").docHeading(1).tocID("exact-frequency-accounting")

        DocText(#"""
        Coordinated frequency hardware splits a cluster decision into a published request and one application on each affected CPU. `KernelSchedulerPlatform.applyPendingFrequency(on:report:)` is the scheduler kernel boundary for that second half. It runs on the owning CPU at the start of its serialized pass, before the pass examines or runs a thread; reschedule-interrupt catch-up and the first pass after idle enter through the same path. The hook performs only bounded hardware/observation work and reports every certified control-point frequency whose boundary the CPU newly crossed. A catch-up pass may cross several published writes; the scheduler forwards each in hardware order rather than collapsing them into the newest frequency. A single-boundary compatibility hook remains for hardware that cannot cross more than one boundary in a pass.
        """#)

        DocText(#"""
        The scheduler forwards that frequency as `frequencyWriteAccepted(cpu:hz:)`, through every portable machine wrapper, instead of asking process-energy accounting to re-read a later shared frequency. It drains the same boundary again immediately after a frequency or thermal pass because a synchronous local write accepted inside the request is already exact evidence; waiting for an unrelated later pass would charge intervening execution to the old control point. This preserves section 26.5's exact old-rate interval even when several coordinated requests complete before a member observes them. A zero frequency is invalid machine composition. Implementations without pending frequency hardware use the default no-boundary hook, while explicit legacy `frequencyChanged` composition remains available for boundaries whose evidence the platform already trusts.
        """#)

        DocText(#"""
        Battery-owner reporting is composed on the scheduler rather than beside it. `sampleEnergyAccount` and `energyAccountPage` enter the scheduler lock, take one Monotonic instant inside that serialization, project exact open CPU intervals through the run book's inverse account-to-CPU links and leave before export continues. Every row in a page therefore has the same instant, while cost follows live rows and CPUs actually bound to them rather than machine CPU count or process-table capacity. The lock-held yield contract is deliberately a bounded fixed-memory copy: allocation, sleeping, another lock or scheduler reentry would turn reporting into a scheduler-latency bug. Contradictory inverse evidence remains a row marked unavailable with committed usage rather than disappearing as zero-energy work.
        """#)

        DocText("Realtime job reservation transactions").docHeading(1).tocID("realtime-job-reservation-transactions")

        DocText(#"""
        Deadline admission has two owners: the scheduler owns per-cluster utilization and queue state, while the job object owner owns entitlement, inherited caps and aggregate job charging. `KernelSchedulerPlatform.transactDeadlineReservation` is the atomic edge between them. The scheduler computes the exact old and new reservation and invokes the hook under the scheduler lock. The job owner validates that replacement against its own serialization, runs the scheduler mutation while that serialization is still held, and commits the job-side replacement only when the mutation committed. `JobReservationLedger.transact` is the portable fixed-memory accounting half of that edge: it validates the ancestry caps, invokes the foreign mutation and commits only on success. A scheduler refusal therefore commits no job charge, while an admitted, reclassified or removed thread cannot leave the job ledger unchanged.
        """#)

        DocText(#"""
        Replacement is never charge-then-undo: the job total excludes the thread's current reservation when placement facts are read, and the transaction replaces old with new exactly. Revocation to ordinary QoS and final teardown use the same edge with a new reservation of zero. Migration does not pass through this edge because it moves an existing reservation rather than creating another one. The lock order is fixed as scheduler lock first and job reservation serialization only inside the hook; a job owner may not enter the scheduler while already holding that serialization. The default implementation is deliberately fail-closed: a composition that has not wired its job object graph cannot silently admit realtime capacity outside the job cap.
        """#)

        DocText("WorkIntervals, donation and accounting").docHeading(1).tocID("workintervals-donation-accounting")

        DocText(#"""
        WorkInterval object operations change scheduler state only through serialized hooks. Membership is validated before any boost is applied, so an unknown or non-resident member cannot leave a partial boost behind. The boost predicate follows section 12.4 exactly: estimated remaining work equal to the remaining window still fits, while one unit more no longer fits and raises the member toward interactive service; after the deadline the boost persists until completion rather than stranding already-late work. Every processor holding a member is told to select again; a member leaving the interval has exactly its independent boost cleared. Frequency demand remains the maximum active demand in the cluster rather than a sum that would overprovision parallel presentation work; `maximumWorkIntervalFrequencyDemand` composes the object owner's serialized active-interval visit with the coordinator's resident-member evidence, scanning only intervals actually in progress because the exact demand changes with time.
        """#)

        DocText(#"""
        Completion history also reaches core choice. The interval object owner can wake a member through `wake(_:workInterval:)` or the scheduler-lock form; the kernel then evaluates the member's interval demand once, takes the maximum with the platform's independent placement demand and passes that floor into the ordinary section 12.8 wake admission. The operation therefore can choose a faster or more capable core for work whose remaining estimate no longer fits a cheaper core, without summing overlapping interval work or weakening ISA, job, deadline, sibling-isolation, thermal or energy rules. Membership is fail-closed evidence at this edge too: a thread absent from the interval is rejected before any queue, residency or interrupt effect is published rather than silently receiving an interval-unaware wake.
        """#)

        DocText(#"""
        QoS propagation is a graph under the scheduler lock. A waiter can raise its owner's effective class only through a validated edge and inherited classes are applied to the run queue that actually holds the owner. Synchronous IPC donation separates the architectural thread executing the frame from the scheduling subject charged for the work. CPU-time and process-energy hooks occur at the exact dispatch or frequency boundary, never as after-the-fact observer estimates.
        """#)

        DocText("Paravirtual CPU accounting").docHeading(1).tocID("paravirtual-cpu-accounting")

        DocText(#"""
        Tarwin-as-guest accounting separates three clocks that bare-metal execution can often treat as one. The Monotonic scheduler clock continues while the host steals a virtual CPU; the architectural invariant counter measures machine execution intervals; and the process/thread CPU clock may advance only for time the host actually ran that virtual CPU while a chargeable thread occupied it. `ParavirtualSchedulerCPUAccountingState` joins the fixed kernel object-clock directory with the time package's machine-wide steal-charge table under the same scheduler lock. `ParavirtualSchedulerCPUAccountingBinding` is only a copyable handle to that pinned state, so every processor can resolve the same migrated thread without copying noncopyable lanes or duplicating run ownership.
        """#)

        DocText(#"""
        Boundary ordering is exact. An incoming run first consumes the interval since the previous charge boundary as uncharged idle or scheduler handoff time, then opens at the post-boundary charge cursor. An outgoing run first partitions its finishing interval into host-run and stolen time, then closes the exact process-clock token at the cursor. Host-stolen time therefore reaches no thread, while pre-accounting lifetime steal totals never enter the first interval. A transiently torn host publication consumes no interval and is retried in a fixed bounded number of consistent-copy reads at the same boundary instant; persistent unavailability, lane corruption, wrong object identity or a process-clock refusal fails the accounting epoch closed. The bounded retry cannot hide a corrupt clock, and the scheduler must never resume a partial clock after missing boundary evidence.
        """#)

        DocText(#"""
        The binding reinterprets the accounting adapter's counter argument as the serialized Monotonic boundary instant. It is not the value committed to process clocks. This distinction is necessary on a virtual machine: committing a raw architectural counter would charge host-preempted time, while committing a live preview could double-charge evidence that the real boundary still owed. `DualCounterCPUWorkIntervalAccountingMachine` keeps that Monotonic accounting boundary separate from the invariant-frequency counter pair owed to WorkInterval accounting, so neither owner receives the other's clock units. Live ThreadCpu and ProcessCpu publication uses the state's serialized `withChargeMachine` edge so timer projection and comparator repair consume the same coherent charge evidence.
        """#)

        DocText(#"""
        `tarwin-sched/ports` supplies the production ordering evidence and boot admission edge for that composition. The architecture barrier type executes `dmb sy` on aarch64, `fence rw,rw` on rv64 and `lfence` on x64 inside each half of the time package's host-record consistent-copy read; the portable scheduler does not assume that one compiler's dependency ordering is an architecture contract. `admitParavirtualSchedulerLaneSet` validates exactly one lane per virtual CPU, exact CPU coverage, no duplicates and the architecture record format before mutating accounting state, then admits the complete set in bounded linear boot passes through caller-pinned bitset scratch. A malformed lane set is therefore composition evidence rather than a partially live machine, while the architecture-specific x64, rv64 and aarch64 forms fix the correct host wire format at the port boundary.
        """#)

        DocText("Paravirtual waiting hints").docHeading(1).tocID("paravirtual-waiting-hints")

        DocText(#"""
        Scheduler waits that know the virtual CPU they wait on use `KernelSchedulerPlatform.spinWait(on:spins:)` rather than a raw architectural pause. The current use is exact and narrow: while one CPU waits for another CPU to finish switching away from a removed thread, the holder CPU is known and the wait remains bounded by repeated observation of queue-owned machine state. `spins` counts the architectural fallback pauses already spent so a platform can keep its own bounded escalation policy without hiding ownership identity.
        """#)

        DocText(#"""
        Only positive host evidence changes behavior. When the platform proves that the holder virtual CPU is preempted, section 23.7 makes continued spinning wasted runner-up time, so the composition yields toward that holder. Missing steal-time records, unknown preemption state, an invalid CPU, a bare-metal machine or a refused directed hint all remain the ordinary `spinHint` fallback. The hook never sleeps inside the scheduler, never allocates and never treats absent evidence as proof that the holder is running; it is a machine-evidence edge, not a scheduling-policy heuristic.
        """#)

        DocText("Hosted composition").docHeading(1).tocID("hosted-composition")

        DocText(#"""
        `TarwinSchedHosted` binds the production kernel scheduler to the hosted macOS machine's virtual CPUs. It copies frequency, idle, capacity and energy tables into pinned storage, composes exact CPU entry state before secondary boot, establishes per-CPU bases and uses the machine's real interrupt masks, deadline comparators, deep lanes, inter-processor interrupts and machine-frame switches. This is strong composition evidence because the production scheduler code really executes on concurrent hosted CPUs.
        """#)

        DocText(#"""
        The hosted evidence boundary remains explicit. A hosted operating point or idle state is a model of machine behavior, not firmware or hardware evidence; a macOS scheduling latency is not a reference-device result; and a successful hosted boot is not a linked native kernel boot. Documentation and test output must preserve that distinction.
        """#)
    }
}
