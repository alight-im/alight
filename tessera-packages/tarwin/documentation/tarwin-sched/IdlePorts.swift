import DocKit

/// Conceptual contract for connecting the scheduler's portable idle governor
/// to architecture-specific deep idle mechanisms.
@DocPage(title: "Tarwin scheduler idle ports", path: "tarwin/sched/idle-ports")
enum TarwinSchedulerIdlePorts {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The scheduler's idle governor is deliberately portable. It predicts an idle interval, applies the kernel's latency policy and chooses an index into the machine's `IdleState` table. It does not know whether that index means a PSCI power-state word, an SBI hart-suspend type, an MWAIT hint or an ACPI port read. `TarwinSchedPorts` owns that mapping. Boot composition validates one immutable parallel table for the machine, after which idle entry is index resolution and one architecture operation rather than firmware-table interpretation.
        """#)

        DocText(#"""
        Prediction is per-CPU evidence, not a global heuristic. Each `SchedulerHeart` records completed idle residencies as its dispatch transitions leave idle and keeps a fixed integer exponentially weighted estimate. The next programmed wake remains a hard upper bound: history may shorten a prediction because interrupts usually arrive earlier, but never lengthen it past a timer the kernel has already armed. Before the first completed residency the governor uses that programmed-wake horizon alone. The estimator is inside the heart so interrupt affinity, resident classes and timer ownership of one lane cannot contaminate another CPU's choice.
        """#)

        DocText(#"""
        The governor and comparator consume one wake composition, not two independently computed answers. `combinedWakeProgramming` folds the run queue's next tickless slice event with the timer queue's coalesced slack horizon after converting the timer's Boot-clock instant into the CPU's Monotonic comparator domain. That same result bounds the idle prediction, is stored in `IdleGovernorPlan.wakeAt` and is programmed before entry. Unrepresentable or unavailable timer evidence dominates every concrete wake and predicts zero idle time: a CPU may remain in its shallow architectural wait, but it must never enter a state from which a timer it cannot represent would be lost.
        """#)

        DocText(#"""
        Tickless means no invented periodic quantum. A lone ordinary thread has no slice-end comparator merely because time passes; events remain for deadline-budget renewal, thermal-cap windows, core-isolation holds and real competition. When no scheduler event and no timer wake exists the plan's wake is `.none` and history alone may justify a deep state. This is why idle-state selection, timer conversion and comparator programming are tested as one behavioral surface rather than as three separate constants.
        """#)

        DocText(#"""
        Every architecture table has the same ownership rule. The scheduler rows are copied once into caller-pinned contiguous storage for `KernelSchedulerPlatform.idleStates(on:)`; the architecture rows remain pinned beside them. Duplicate architecture states, mismatched storage, overflowing latency arithmetic and, on x64, MONITOR/MWAIT hints contradicted by CPUID evidence are composition failures. They are not filtered into a plausible-looking table because a partial table would make energy and residency measurements describe a different machine than firmware enumerated.
        """#)

        DocText("Fail shallow, never lose a wake").docHeading(1).tocID("fail-shallow")

        DocText(#"""
        The idle loop enters deep state only after it has released the scheduler lock and while interrupts are masked. If no governed state is selected, if a selected row is absent, or if an architecture entry operation refuses its preconditions, the lane falls back to the architectural wait: WFI on aarch64 and rv64, HLT on x64. That fallback is semantically shallow but correct because every work wake is still an interrupt. A firmware failure is reported distinctly in the lane outcome even though the scheduler platform hook returns void; diagnostics must not count it as successful deep-state residency.
        """#)

        DocText(#"""
        Every architecture carries the local-timer fact into its idle row. When the governor has programmed a deadline wake, a state for which CPUID, ACPI or device-tree evidence says the CPU's own timer stops is refused and the lane uses its architectural wait instead: entering it could erase the deadline that bounded the prediction. With no programmed wake the same state remains valid because work wakes are interrupts. The hosted kernel composition follows the same rule with timer-retention evidence copied beside its pinned idle rows. An always-on or broadcast wake timer can relax this refusal only after a machine composition proves that replacement wake exact; the port does not invent it from a deep-state flag.
        """#)

        DocText(#"""
        x64 has one further machine invariant. MONITOR/MWAIT requires the expected wake-word value to have been read before the scheduler decided there was no work. `KernelSchedulerPlatform.prepareIdleWait(on:)` is the kernel hook for that bounded observation; the x64 lane arms a pinned one-shot record there and consumes it on entry. If the hook did not run, the lane falls back rather than reusing stale evidence.
        """#)

        DocText("Context and evidence boundaries").docHeading(1).tocID("context-boundaries")

        DocText(#"""
        aarch64 and rv64 non-retentive states can lose architectural context. Their lanes therefore bind a per-CPU suspend context supplied by composition; the port does not allocate or derive one. Lazy floating-point and vector ownership remains the scheduler machine's responsibility, while the architecture entry routines preserve or restore only the kernel context their contracts name. rv64 and aarch64 firmware outcomes preserve whether context was lost so residency and correctness evidence remains exact.
        """#)

        DocText(#"""
        Hosted tests prove table copying, duplicate and malformed-row refusal, CPUID admission, index parity between the portable governor's selection and the architecture row, and the shared entry predicates: timer-stopping rows are admitted only without a programmed wake and x64 MONITOR/MWAIT is admitted only with both a wake word and a fresh observation. Embedded compile checks instantiate the production entry lanes for aarch64-none, x64-none and rv64-none, whose thin entry switches consume those same decisions. Neither form of evidence claims physical power behavior: acceptance still requires native firmware tables, measured wake latency, timer retention, residency accounting and energy measurement on reference hardware.
        """#)
    }
}
