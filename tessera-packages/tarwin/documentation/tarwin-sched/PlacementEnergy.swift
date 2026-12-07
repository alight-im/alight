import DocKit

/// Conceptual contract for SMP placement, energy-aware selection, frequency
/// control, idle selection and thermal reaction.
@DocPage(title: "Tarwin scheduling placement and energy", path: "tarwin/sched/placement-energy")
enum TarwinSchedulerPlacementEnergy {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Placement is a proof about the machine's published facts, not a heuristic scan. A candidate CPU must be online, have every instruction feature the thread requires, satisfy the job-isolation rule for vulnerable sibling hardware threads, satisfy the Background-to-efficiency-core rule and satisfy the Utility idle-plus-thermal-headroom rule before rank is considered. Realtime admission and migration also require the destination run queue and destination cluster deadline ledger to admit the exact reservation. A failure is a refusal with evidence; it is never converted into a lower-priority admission.
        """#)

        DocText(#"""
        The scalable placement board groups CPUs with identical static placement properties into contiguous classes. A wake first chooses the best class tier and then probes only a bounded number of unloaded members, falling back to a bounded rotating sample of loaded members. This keeps one wake proportional to the class and machine constants rather than the whole CPU count. Idle pull and periodic cluster balance repair what a bounded sample cannot see; they are part of the design, not an optional optimization layered over an unbounded wake.
        """#)

        DocText("Capacity and frequency").docHeading(1).tocID("capacity-and-frequency")

        DocText(#"""
        Firmware capacity is normalized to parts per billion of the fastest invariant-work CPU in the machine. Frequency-point capacity is normalized inside its coordinated domain, while energy cost is microwatts per machine-reference CPU of throughput so heterogeneous clusters remain comparable. Rounding is directionally conservative: capacity is rounded down and energy cost up. Contradictory or unrepresentable firmware evidence rejects the whole model rather than producing an energy-optimal-looking fiction.
        """#)

        DocText(#"""
        A frequency domain can contain CPUs with different maximum capacities. Utilization therefore weights every execution window by that CPU's machine-reference capacity in both numerator and denominator. The exact aggregate is computed with wide fixed-point arithmetic; equal capacities cancel exactly to the homogeneous measure. A busy little CPU does not demand the same frequency as a busy big CPU merely because both are busy for the same nanoseconds.
        """#)

        DocText(#"""
        The frequency governor combines measured utilization, the maximum QoS boost currently running in the cluster and active WorkInterval demand, then chooses the least-energy coordinated point that meets demand. If none meets it, the greatest capacity is chosen. Hardware is asked at most once per pass and only when the wanted point differs from the last accepted point. A refusal records no acceptance and is retried; it is never treated as enforcement evidence.
        """#)

        DocText("Exact process energy evidence").docHeading(1).tocID("process-energy-evidence")

        DocText(#"""
        Section 26.5 accounting uses a different energy value from placement. Placement ranks states by microwatts per machine-reference CPU of throughput so heterogeneous work can be compared; process accounting needs the total sustained power of the CPU at the frequency actually observed. `buildSchedulerCPUEnergyAccountingModel` therefore derives dense per-CPU frequency/power tables from the same normalized firmware evidence and `SchedulerCPUEnergyAccountingModel` answers only exact certified frequencies. `KernelSchedulerFirmwareComposition` performs that derivation in the same fail-closed boot generation as placement, so scheduling and accounting cannot accidentally consume different firmware versions. A frequency absent from the table is unmodelled time, never an interpolation invented by the kernel.
        """#)

        DocText(#"""
        The accounting copy is one compact table per CPU even where input owners share firmware rows. That ownership boundary prevents a later correction for one CPU from rewriting another CPU's certified evidence, while binary search inside the CPU's own static table keeps a dispatch or frequency boundary independent of machine CPU count, process count and accounting history. Empty tables are meaningful: they mark a CPU unmodelled rather than letting a guessed rate contaminate battery reporting.
        """#)

        DocText(#"""
        Scheduler and power packaging keep their model types separate so neither layer acquires a forbidden dependency. The native kernel scheduler can now charge directly through `SchedulerEnergyAccountingMachine`; the separate power-package copy remains the hosted compatibility edge where the older object owner still expects `CPUEnergyModelSet`. Composition must translate representation, never evidence. `copySchedulerCPUEnergyAccountingModel` copies exact per-CPU frequency/power rows from the validated scheduler model into caller-pinned `CPUEnergyModelSet` storage, preserves empty unmodelled CPUs and validates the finished power model before it can charge a process. Undersized or malformed output refuses the whole copy. `HostedKernelCPUEnergyModelCopy` is the hosted boot-owned form of that edge: it sizes, pins and publishes the point, range and model-record storage as one lifetime object suitable for `HostedKernelSchedulerOwner.energyModels`. This boot-time linear copy is the point at which firmware evidence enters the power package; dispatch and frequency boundaries only perform the model's exact per-CPU lookup.
        """#)

        DocText("Dispatch-time energy ledger").docHeading(1).tocID("dispatch-time-energy-ledger")

        DocText(#"""
        `SchedulerEnergyRunBook` is the scheduler-native fixed-memory ledger for the dispatch path. Each CPU owns one cache-line-sized boundary slot, while process accounts own atomic accumulation cells. A switch, exact accepted frequency write or explicit scheduler-tick settlement closes only the calling CPU's open interval, so no global ledger lock enters preemption-off execution. Intervals before the first boundary, during scheduler handoff, in idle and in kernel threads are machine time rather than process energy.
        """#)

        DocText(#"""
        `SchedulerEnergyAccountingMachine` joins that book to the scheduler machine hooks. Donation identity is preserved because account lookup uses the charged subject after the inner machine applies its donation ownership rule. Accepted frequency evidence is the exact control point forwarded by the kernel frequency composition; a frequency absent from the validated model is accumulated as unmodelled runtime, never estimated from a neighbor. Generationed account opening and retirement prevent a recycled process slot from receiving the prior generation's energy, while femtojoule remainders preserve exact fractions across samples until enough evidence forms a whole microjoule.
        """#)

        DocText(#"""
        `SchedulerEnergyAccountOwner` is the serialized object-owner counterpart outside the dispatch path. It opens generationed accounts over fixed process slots, drains completed run-book intervals, keeps exact CPU femtojoule fractions across samples and closes an account only after the run book proves no CPU can still bind that generation. Battery-usage scans and pages follow an intrusive live-account list, so reporting cost is proportional to live rows rather than process-table capacity or recycled history. Their instant forms also project intervals still open on CPUs at one scheduler-Monotonic instant. The run book keeps an intrusive inverse list of only the CPUs bound to each account, so this projection does not scan machine CPU capacity; it is read-only evidence and never commits the interval a second time. A reversed cursor or contradictory inverse link yields the row with committed usage and explicit unavailable evidence rather than dropping the process or publishing a partial projection as complete.
        """#)

        DocText(#"""
        GPU, display and radio energy enter the same owner only as trusted per-context cumulative driver counters. Binding records a baseline without charging it, monotonically increasing sequence and cumulative values add exactly their difference, a terminal report is folded once before unbinding, and a lost counter increments explicit loss evidence instead of making the process look zero-energy. A live driver binding or CPU run prevents account close, while generationed counter and account tokens make recycled slots reject stale reports.
        """#)

        DocText("Energy-aware wake ranking").docHeading(1).tocID("energy-aware-wake-ranking")

        DocText(#"""
        The energy package refines static capacity and energy facts with normalized per-state tables. CPUs belong to one placement class only when the evaluation inputs are equivalent, including the content of their normalized tables rather than merely equal storage positions. One representative is evaluated per class; dynamic facts such as online state, load, idle state and sibling occupation remain per-member decisions. This separation is what keeps exact energy evidence compatible with large-machine scheduling cost.
        """#)

        DocText(#"""
        For a demand and thermal ceiling, the least-energy state that meets the demand wins. If no state meets it, the greatest capacity wins; ties use lower energy and then lower frequency. If every state is above the ceiling, the slowest state is the least damaging fallback because hardware cannot honor the ceiling exactly. An unmodelled CPU is explicitly marked unmodelled and uses its published static energy rather than a fabricated operating table.
        """#)

        DocText(#"""
        `EnergyWakeEvaluationTable` is the pinned machine-table form used by a kernel composition. It validates every flattened state range once at boot, then evaluates only the asked CPU's slice at a wake or balancing decision. The scheduler kernel passes the current cluster ceiling at the instant of placement, so thermal pressure changes the evidence without mutating boot tables. Internally inconsistent results fail their placement class closed; missing tables fall back to the static capacity and energy summaries already carried by the scheduler.
        """#)

        DocText("Kernel composition").docHeading(1).tocID("kernel-composition")

        DocText(#"""
        `KernelEnergyTables` is the boot composition boundary between these energy proofs and the scheduler kernel's static platform hooks. It validates the flattened placement-state and coordinated-frequency tables once, pins them without copying, then answers `frequencyDomain` by slicing exactly one cluster and `wakeEnergyEvaluation` by evaluating exactly one CPU under the platform's current thermal ceiling. `KernelEnergyAwareSchedulerPlatform` supplies those two kernel hook implementations from the same object; hardware frequency writes, work-interval demand and the dynamic ceiling remain explicit platform operations. A malformed table rejects boot composition whole rather than letting frequency control and wake placement consult different partial versions of the machine.
        """#)

        DocText(#"""
        Wake evaluation alone is not enough to make a representative truthful: the scheduler must also know which CPUs have equivalent evaluation inputs. `KernelEnergyPlacementClasses` is the allocation-free boot proof for that fact. It requires the kernel CPU description and energy placement description to agree in order and in static facts, compares normalized state-table content rather than flattened storage positions, and publishes nonzero class identifiers while preserving zero as the explicit unrefined composition. `KernelEnergyBootComposition` joins the two proofs, writing finished scheduler CPU descriptions only after both the evaluation tables and the classification validate. A contradictory machine, malformed state range or preassigned class rejects boot instead of silently letting one CPU's energy result stand for a non-equivalent sibling.
        """#)

        DocText(#"""
        `KernelSchedulerFirmwareComposition` is the complete decoded-firmware boundary above those proofs. One build consumes parallel kernel-ordered capacity, performance-state, feature, core and sibling-vulnerability facts; normalizes invariant capacities; intersects coordinated frequency states; derives static placement energy and exact per-frequency process-energy tables; constructs matching scheduler and energy CPU descriptions; classifies exact placement equivalence; and publishes the finished topology for `KernelScheduler.compose`. Boot therefore cannot wire a fast hand-written scheduler topology beside slower energy tables, or classify one firmware machine while scheduling another. The build is fail closed over the whole machine: overlapping flattened ranges, unused state rows, noncompact frequency clusters, contradictory capacity or power evidence and classification failure discard the entire output generation rather than leaving a partially normalized machine in pinned memory.
        """#)

        DocText(#"""
        Firmware table sharing has an explicit ownership rule. The coordination output is position-correlated, so overlap is valid only when two CPUs name exactly the same range and exactly equal capacity evidence, making every normalized output byte identical. That is genuine sharing of one immutable firmware table and needs no duplicate copy. Every partial overlap, or a shared range attached to different capacity evidence, is refused rather than letting the second CPU overwrite the first CPU's normalization and then comparing whichever table happened to be written last.
        """#)

        DocText(#"""
        `KernelSchedulerEnergyBinding` is the kernel-port half of dispatch accounting. It uses exactly the `SystemClocks` object passed to `KernelScheduler.compose` for Monotonic boundary conversion and delegates account lookup plus current-frequency evidence to the platform's object and hardware hooks. `makeKernelSchedulerEnergyMachine` joins that binding, the firmware composition's validated `cpuEnergyAccounting` model and a caller-pinned `SchedulerEnergyRunBook` around the architecture's inner machine for one CPU. Its result is the type a composed platform installs as `Platform.Machine`; keeping the inner machine type distinct prevents an already composed scheduler machine from being wrapped a second time and proves the result satisfies `KernelScheduler.compose` exactly.
        """#)

        DocText("Idle and thermal pressure").docHeading(1).tocID("idle-and-thermal-pressure")

        DocText(#"""
        Idle selection uses the next programmed wake evidence and the latency tolerance of the thread classes resident on the processor. A deeper state must fit both the predicted idle interval and its target residency; local timer stop and context loss are machine facts, not values the governor invents. With no suitable state the CPU uses the shallowest architectural wait. There is no periodic idle tick.
        """#)

        DocText(#"""
        Thermal pressure is applied in the protection order of section 26.4. The cluster frequency ceiling is lowered and hardware is asked first; Background, Utility and UserInitiated runtime caps are then installed in every run queue of the cluster under the same scheduler serialization. A missing or refused frequency-enforcement proof escalates enforcement toward Critical without changing the measured pressure processes observe. Recovery uses the reverse publication order: frequency may rise while old class caps still hold, after which the caps are removed.
        """#)

        DocText(#"""
        Placement reads headroom from the enforcement evidence, never from a request attempt. In the energy coordinator this is the reaction object that enforced thermal policy; in the kernel scheduler it is the derived placement environment republished after each frequency or thermal pass. Headroom exists only for an unconstrained nominal state with positive evidence that an accepted frequency point is in force at or below the ceiling. A request attempt, unknown boot frequency, pending transition or hardware refusal is not headroom. This prevents discretionary Utility work from being moved onto performance cores on the strength of merely attempted thermal control.
        """#)
    }
}
