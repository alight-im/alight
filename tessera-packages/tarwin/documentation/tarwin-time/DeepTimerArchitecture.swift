import DocKit

/// Conceptual architecture of Tarwin's per-CPU deep timer lanes, coalescing,
/// migration, remote repair and machine-wide clock transitions.
@DocPage(title: "Tarwin deep timers", path: "tarwin/time/deep-timers")
enum TarwinDeepTimerArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Deep timekeeping is the kernel-end architecture beneath timer objects, scheduler sleep queues, power deadlines and idle entry. Its central rule is that the architectural comparator belongs to exactly one CPU lane. A foreign CPU may mutate timer ownership through the lane's serialized boundary, but it never programs hardware it does not own; instead the mutation computes exact evidence of whether the owner must be kicked to repair its comparator.
        """#)

        DocText("Lanes and deadline centers").docHeading(1).tocID("lanes")

        DocText(#"""
        A deep timer lane owns its CPU's one-shot architectural comparator. Timer queues do not each program hardware. They publish a coalesced earliest closing window into the lane's deadline center, keyed by a validated source registration. The center composes lane-owned Monotonic and Boot deadlines with external sources such as UTC queues and CPU-time accounting projections. Unavailable evidence is not a deadline and never becomes a fabricated concrete compare.
        """#)

        DocText(#"""
        Interrupt service drains due timers before republication and performs one comparator repair after every source has had the opportunity to publish its post-drain state. This single-write ordering prevents an interrupt storm in which each queue reprograms the same hardware for a progressively older view of the machine.
        """#)

        DocText(#"""
        Ownership audit follows the same fixed-storage rule as delivery. Lane-owned Monotonic and Boot queues expose active cookies by domain or as one domain-tagged union, while UTC and CPU-time queues expose their own active cookies. Enumeration uses the live deadline-heap prefix, so cost follows active occupancy rather than the 65,536-slot backing capacity, and heap order is diagnostic evidence rather than a firing-order promise.
        """#)

        DocText("Slack, coalescing and tickless operation").docHeading(1).tocID("coalescing")

        DocText(#"""
        Timer slack is part of the deadline contract. A one-shot timer may fire no earlier than its deadline and no later than the end of its slack window; overlapping windows can therefore share one comparator interrupt. Coalescing chooses the earliest closing window, not merely the earliest deadline, because firing at the deadline of a high-slack timer would waste exactly the machine wake-ups slack exists to avoid.
        """#)

        DocText(#"""
        Idle CPUs and CPUs running one thread have no periodic tick. The comparator exists only when deadline evidence requires it. After the final timer drains, the hardware remains disarmed even if the counter continues running. Tickless behavior is therefore observable machine behavior, not an implementation hint.
        """#)

        DocText("UTC and execution-time sources").docHeading(1).tocID("external-sources")

        DocText(#"""
        UTC queues store wall-clock deadlines in UTC. Only the projected Boot window is published into a lane, so a step, slew or leap smear never rewrites timer objects. Clock transitions republish those projections before comparator repair. CPU-time queues are different: delivery is authoritative in consumed ThreadCpu or ProcessCpu time, while Monotonic is only the architectural retest that accounts for continuous execution. Missing accounting evidence is explicit uncertainty rather than withdrawal of a live deadline. Their foreign-CPU mutation boundary follows the same rule as UTC: queue mutation, accounting projection and owner-kick evidence are one serialized operation, while comparator hardware remains exclusive to the lane owner.
        """#)

        DocText(#"""
        On paravirtual machines the accounting sample itself is composed before publication. Scheduler-end charge evidence closes the outgoing thread interval; scheduler-start charge evidence consumes the handoff gap as idle before opening the incoming run. Timer publication consumes total process/thread CPU time and, for a process, reads all active vCPUs against one monotonic instant. A raw per-vCPU cursor is never projected as if it were consumed process time, because lanes can migrate and a process can run concurrently on several vCPUs. Interrupt-safe publication keeps that joined sample, deadline-center mutation and comparator repair inside the same architectural mask.
        """#)

        DocText("Architectural comparator boundary").docHeading(1).tocID("comparator-boundary")

        DocText(#"""
        The lane speaks in the machine clock's counter domain and the architecture adapter owns translation. On x64 the direct TSC-deadline adapter cannot exist before per-CPU capability evidence: CPUID must advertise x2APIC, TSC-deadline and invariant-TSC support on the CPU itself, and the live APIC-base state must have the APIC enabled in x2APIC mode. Firmware or hypervisor advertising is only input to that proof, and cross-CPU synchronization remains the separate rendezvous question. On x64 paravirtual machines the clock domain is synthetic nanoseconds because the host's scaling record is rational evidence, not necessarily an integral frequency. The adapter consumes the scaling record through its CPU-bound clock lane rather than a loose pointer, proves a stable scale/counter pair for every operation, turns a synthetic compare into the minimum raw counter whose forward conversion cannot fire early, and hands that word to the architectural comparator. The concrete x64 port uses the same LFENCE-bracketed TSC veneer as the direct comparator and an exported LFENCE load barrier for the versioned record copies. Torn or unstable evidence makes the clock unreadable and refuses programming; an already-reached reanchored target is programmed for immediate delivery rather than silently dropped.
        """#)

        DocText(#"""
        On aarch64 the physical and virtual timer adapters are not interchangeable evidence. The VHE host composition uses the physical comparator; a virtual-comparator adapter exists only with an `ArmVirtualCounterProof` proving that CPU's offset register is zero. That construction rule is the boundary at which the specification's `CNTVCT_EL0` source becomes correct: below it the port owns privileged register access, above it the lane can treat counter words as one machine epoch.
        """#)

        DocText(#"""
        On rv64 the Sstc adapter likewise carries `RvSstcCapabilityProof`. Firmware's extension advertisement is admission input, not proof of the live per-hart CSR. During clock-epoch boot, with timer interrupts masked and no deadline dependent on the comparator, composition writes the bitwise complement of the initial `stimecmp` word, requires exact readback, restores the original word and requires exact readback again. The complement exercises every bit of the rv64 register. A deep adapter cannot otherwise exist, so a hart without usable Sstc reaches refusal before any deadline is programmed.
        """#)

        DocText("System-sleep evidence").docHeading(1).tocID("system-sleep")

        DocText(#"""
        Idle wake evidence and system-sleep evidence are different questions. Idle may use every concrete lane deadline because any timer wakes the CPU; system sleep may use only timers individually marked as wake sources. A deep lane therefore exports a separate sleep fold over its private Monotonic and Boot queues rather than making power composition reinterpret the deadline center. Ordinary Monotonic and Boot timers produce no alarm, a Boot wake source contributes its coalesced closing window, and a Monotonic wake source refuses admission because a stopped clock cannot be carried by an independent alarm.
        """#)

        DocText(#"""
        The lane fold intentionally excludes external deadline-center registrations. The center stores a projected window, not the wake mark or clock ownership of the object behind that projection. UTC queues, timer-object tables and scheduler sources fold their own evidence into the same `SystemSleepTimers` value, whose generic wake-plan/admission inclusion operation is the single composition point. This keeps unavailability dominant and avoids scanning timer storage: each owner supplies heap-root evidence under its existing serialization.
        """#)

        DocText("Mutation, migration and remote repair").docHeading(1).tocID("migration")

        DocText(#"""
        Queue mutation, center publication and comparator repair form one serialized operation. Interrupt-safe forms hold the architecture mask across the whole composition, including refusal paths. Cross-CPU forms compute remote-comparator need before serialization is dropped: an owner is kicked only when the new evidence is earlier, unproven, already closed or impossible to convert. A later harmless wake is allowed to replan lazily because waking once too early is correct, while missing an earlier deadline is not.
        """#)

        DocText(#"""
        CPU offline and scheduler migration move exact timer ownership rather than cancel-and-rearm. The destination must accept the exact record before destructive export, preserving deadline, already-computed window end, periodic phase, cookie and wake-source mark. Migration emits old-key-to-new-key evidence so fixed-capacity owners can rekey without scanning or allocating. UTC migration preserves the wall-clock deadline itself and republishes only the Boot projection. When a foreign CPU performs lane-owned, UTC, CPU-time or external system-clock migration, both lane centers are republished before either comparator decision is sampled, and the result carries independent source- and destination-owner kick evidence; neither architectural comparator is written by the migrating CPU. For lane-owned Monotonic and Boot queues this boundary is `migrateTimersAndRemoteNeed`: the exact migration, both republications and both owner decisions are one serialized operation, so a scheduler never has to infer comparator kicks after dropping the lane locks.

        CPU offline is a two-phase machine operation rather than a loop around that primitive. The source CPU first quiesces its own lane: epoch membership is validated and its architectural comparator is disarmed, producing proof bound to the lane identities. The destination CPU then validates both CPUs' epoch state, the destination's refresh participation, complete output space for every key remapping, and complete per-domain destination capacity before the first export. Capacity means free slots, generation space, clock binding and wake capability together. External sources are part of the same pre-mutation proof: the machine operation invokes a nonmutating owner preflight against the exact lane pair before any export, so a full UTC queue, missing remap storage or wrong registration cannot be discovered halfway through offline. Only after that joint preflight does migration move the lane-owned timers, invoke owner-specific external-source evacuation, repair the destination comparator and withhold the source from future clock-refresh captures. Failure after movement carries exact moved and comparator evidence; timer ownership never becomes ambiguous merely because CPU offline cannot complete.
        """#)

        DocText(#"""
        The external owner boundary is typed rather than a convention hidden in a closure. A `DeepUTCOfflineEvacuationPlan` binds the source and destination Boot registrations because UTC deadlines remain UTC while only their Boot projection moves. A `DeepThreadCPUOfflineEvacuationPlan` or `DeepProcessCPUOfflineEvacuationPlan` binds Monotonic registrations because that domain is only the architectural retest for consumed CPU time; migration preserves the consumed-CPU deadline itself and republishes both retest projections from one coherent scheduler accounting sample. Missing accounting evidence is explicit uncertainty, never a dropped or reinterpreted deadline. A `DeepSystemClockOfflineEvacuationPlan` serves external Monotonic and Boot `OneShotTimers` owners such as scheduler sleep queues: the configured domain must match both queue clock identities and both registrations, positive evidence that matching queues cannot achieve merely by matching each other.

        Every adapter proves complete queue capacity and key-remap storage before mutation, repeats that proof inside the evacuation serialization, migrates exact pending armings with both projections republished, and withdraws the source lane registration. None programs comparator hardware: the enclosing CPU-offline operation performs the one destination repair after every external owner has completed. The lane still does not know which scheduler or accounting object owns a registered center source; the owner binds those objects to the typed plan inside the nonmutating preflight and serialized evacuation closures.
        """#)

        DocText("Machine clock transitions").docHeading(1).tocID("machine-transitions")

        DocText(#"""
        A UTC correction, suspend or resume is machine-wide even though comparators are CPU-local. The clock-refresh rendezvous captures the exact target CPU set, publishes the clock first, refreshes the initiating lane before accepting delivery, and completes only when every target acknowledges the exact generation after republishing projections and repairing its own comparator. A missing acknowledgement is uncertainty, never assumed success. In the admission-owned form that set is not a parallel caller-maintained list: it is exactly the CPUs proven into the current counter epoch and currently participating in refresh, captured only after the generation reservation so a busy attempt cannot damage the active generation's evidence.

        The normative UTC projection is typed rather than a hook convention. `DeepUTCTimerQueue` owns lane refresh, awake transition, resume, machine-initiation and target-service forms that republish its Boot projection inside the same clock snapshot and lane serialization as the lane-owned refresh and comparator repair. Machine initiation covers both the explicit-target form needed before secondary-CPU admission and the ordinary epoch-owned form whose target set is exactly the admitted refresh participants. The generic external-projection hook remains for compositions with additional owner types, but the canonical UTC path cannot forget the projection or acknowledge a generation while the pre-transition wall-clock window is still programmed.
        """#)

        DocText(#"""
        CPU offline makes that participation distinction explicit. Withholding an admitted CPU is prospective: it does not rewrite or cancel a generation already captured, because remote CPUs may already be serving exactly that ticket. The offline serialization must first resolve the target's outstanding obligations, after which future transitions skip the CPU even though its epoch proof remains stable. Bringing the CPU back is not a bare bit set. `deepAdmitRefreshedClockCPU` first republishes the returning lane and programs its comparator from the current clock, then admits it to later captures. The interrupt-safe form keeps that repair and participation mutation inside one mask/restore critical section.
        """#)

        DocText(#"""
        Sleep entry is an irreversible comparator-disarm rendezvous; resume is a new counter epoch in which even a numerically unchanged compare word must be written again because power loss discarded the architectural program. Both use the same explicit target evidence rather than scanning unrelated CPUs or relying on timeout as proof of safety.
        """#)
    }
}
