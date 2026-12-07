import DocKit

/// Conceptual architecture of Tarwin-as-guest paravirtual timekeeping,
/// steal-time accounting, directed hints and waiting policy.
@DocPage(title: "Tarwin paravirtual timekeeping", path: "tarwin/time/paravirtual")
enum TarwinParavirtualTimekeeping {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        When Tarwin itself runs as a guest, the host is part of the machine's time evidence. The guest must detect that environment without speculative probes, consume host-published clock and steal-time records with exact wire semantics, and avoid burning host CPU time spinning for a virtual CPU the host is not running. These mechanisms live beneath the clock, scheduler and synchronization consumers in the time package rather than in the hypervisor-hosting package above them.
        """#)

        DocText("Detection before use").docHeading(1).tocID("detection")

        DocText(#"""
        Detection is architecture-specific evidence. x64 requires the hypervisor bit and scans the bounded stacked KVM-compatible interface range for a signature whose maximum leaf covers the feature leaf. aarch64 requires SMCCC 1.1 and proves PV_TIME through architecture discovery plus the feature query; Tarwin's vendor UID separately governs directed hints. rv64 interprets the probed SBI steal-time and Tarwin extensions after virtualization mode is already established. Absence of evidence selects the architectural fallback; it never means probe the record or hypercall anyway.
        """#)

        DocText(#"""
        Feature detection also separates clock presence from clock stability. The KVM-compatible stable-clock feature and the scaling record's stable-counter flag are both required before one x64 sample can be treated as machine-wide evidence. Without both, a sample remains evidence only for the virtual CPU whose record supplied it.
        """#)

        DocText("Registration and UTC evidence").docHeading(1).tocID("registration")

        DocText(#"""
        x64 clock registration is two different operations. The system-time MSR registers the per-vCPU scaling record; the wall-clock MSR asks the host to publish UTC at paravirtual system-time zero. Registration operands are validated as one complete plan before either MSR is written: a base or any part of the publication extent outside the physical-address width, bad alignment or a record straddling a page produces no half-registered clock. Readback comparison for the enabled records is exact rather than a presence guess.
        """#)

        DocText(#"""
        Execution of a validated x64 plan keeps that ordering explicit. The boot CPU's complete registration publishes the global wall clock first and then registers its scaling record, so a refused scaling write does not leave a continuing host clock registration hidden behind a successful wall publication. Execution stops at the exact failed stage and reads the system-time MSR back once after both writes; unavailable or unequal readback is uncertainty, never success. The wall clock is global boot evidence rather than per-vCPU state, so secondary CPUs use a system-time-only plan and never rewrite it merely to register their own scaling records. Steal-time registration is likewise executed as one exact MSR write plus exact enabled readback on the CPU owning the record.
        """#)

        DocText(#"""
        The wall-clock record is read with the same consistent-copy discipline as the scaling record. A UTC seed is composed only when two consecutive scaling-record copies are unchanged around the architectural counter sample, proving that the host did not replace the conversion across that sample. The seed names the exact counter instant it used; later clock publication must use that instant rather than pairing the computed UTC with a casually reread counter.
        """#)

        DocText(#"""
        Clock registration is not complete when its MSR readback succeeds: the guest still has to know which virtual CPU owns which scaling record and how long that memory remains host-writeable. x64 clock lanes make that ownership explicit. The boot CPU's complete setup validates CPU identity, positive clock evidence, physical placement, both virtual record shapes and exact virtual-to-physical translation evidence before either MSR write, then returns the global wall-clock binding and boot lane only after exact enabled readback. Secondary CPUs use the system-time-only operation with the same exact translation proof, so registering another lane never republishes global UTC evidence and never registers memory other than the lane the guest will read. Lane equality includes both CPU identity and exact record memory, and system-time teardown requires exact disabled readback before memory may be unpinned.
        """#)

        DocText(#"""
        The lane is also the preferred bootstrap and comparator input. A synthetic machine clock is sampled from a bound lane, and the UTC-bearing form reads the bound wall-clock record at exactly the same proven scale/counter snapshot. The deep x64 timer port carries that lane into inverse comparator conversion, so reading time and programming hardware cannot drift apart into separately owned raw record pointers. The complete comparator constructor also requires an x64 TSC-deadline capability proof for that same vCPU, so host scaling evidence and local-APIC capability evidence cannot be wired to different processors. This keeps record ownership, CPU identity and UTC/counter pairing in one composition rather than letting a caller assemble them from unrelated pointers. Per-vCPU instability remains explicit: without both stability bits a lane sample is evidence only for its own virtual CPU and cannot become the machine clock.
        """#)

        DocText("Forward and inverse conversion").docHeading(1).tocID("conversion")

        DocText(#"""
        The x64 scaling record converts a counter delta into nanoseconds with fixed-point arithmetic. Tarwin implements that conversion in the format's exact modular form, including wrapping at a published anchor. Deadline programming needs the inverse: the minimum counter delta whose forward conversion reaches the requested nanosecond instant. A truncated inverse would fire early and an over-rounded inverse would fire late, so the inverse carries exactness evidence instead of hiding either error. Its core division is bounded three-limb base-2^32 division with native word operations, so the hot comparator path neither scans bits nor depends on compiler-runtime 128-bit division unavailable to a freestanding kernel.
        """#)

        DocText(#"""
        Neither direction is valid when the scale and counter are paired casually. A counter snapshot samples the architectural counter around two independent consistent copies of the scaling record and requires both copies to be identical, proving that the host did not replace the conversion across the sample. The snapshot carries the exact counter instant, its converted system time and machine-stability evidence. Deadline programming uses the inverse in that proven scale epoch; a consumer that observes a new host publication takes a new snapshot rather than reusing stale conversion evidence.
        """#)

        DocText(#"""
        The rational tick rate published by the record is exact evidence. An integer frequency exists only when the rational is exactly integral; rounding it would manufacture drift the host never published. Consumers that cannot represent the rational must refuse or use the conversion/inverse pair, never silently substitute a nearby frequency.
        """#)

        DocText("Synthetic clock composition").docHeading(1).tocID("synthetic-clock")

        DocText(#"""
        Tarwin's ordinary clock machinery represents the counter as an integral frequency. A paravirtual scale that is not exactly integral therefore cannot be passed to it as hertz. The composition boundary instead uses a synthetic counter whose tick is one nanosecond of paravirtual system time. Inside the clock this makes conversion exact; all fixed-point complexity stays at the machine boundary, where each counter read pairs the architectural counter with an unchanged scaling-record epoch.
        """#)

        DocText(#"""
        Synthetic counter words are system time plus one, reserving zero as fail-closed no-evidence on hardware surfaces whose read contract cannot return an optional. Bootstrapping requires both machine-stability facts, and an initial UTC seed is accepted only when its raw counter and system-time sample are exactly the snapshot used as the clock origin. The UTC composition can therefore read the wall-clock record against a supplied snapshot rather than forcing a second, later counter sample. This prevents a UTC base computed in one scale epoch or at one counter instant from being paired with another.
        """#)

        DocText(#"""
        The deep comparator boundary performs the inverse transformation. It receives a synthetic nanosecond compare from the tickless lane, rereads the scale/counter pair, and programs the underlying x64 comparator with the minimum raw counter word whose forward conversion reaches the target. If a host reanchor has already reached the target, the sampled counter is programmed for immediate delivery rather than dropping the timer. Torn, unstable or unrepresentable evidence refuses the operation and makes the clock unreadable instead of inventing time.
        """#)

        DocText("Booting the machine clock").docHeading(1).tocID("boot-composition")

        DocText(#"""
        A paravirtual machine does not calibrate anything. Calibration measures an unknown oscillator against a reference; the host scaling record is already exact rational evidence, so the deep clock-start composition consumes the registered lane directly. The boot rendezvous takes exactly two architectural counter samples inside the lane's unchanged-scale proof, reads the bound wall-clock record against that same snapshot and constructs the kernel clock in the synthetic nanosecond domain. The origin, the UTC base and the comparator conversion therefore all name one instant rather than three independent samples glued together in boot code.
        """#)

        DocText(#"""
        Starting the clock produces exact outcomes rather than a nullable result. Missing clock feature evidence, a torn or backwards scale rendezvous, per-CPU-only stability, the one unrepresentable system-time word, an unpublished or torn wall-clock record, UTC overflow and clock-domain refusal are distinct answers, because they demand different boot behavior: a torn read is transient, while per-CPU-only stability means the machine can never have one clock. A UTC-absent boot is a deliberate clock shape for a machine whose time service steps UTC later; it is never the silent outcome of lost wall-clock evidence. The start carries the lane ownership beside the clock state and the time page accepts it directly, so no composition can boot a paravirtual clock by fabricating calibration evidence.
        """#)

        DocText(#"""
        Secondary virtual CPUs join the machine clock differently than on bare hardware. The architectural admission rendezvous compares raw counter samples because independent oscillators share no epoch until measured. Virtual CPU raw counters are host-controlled values with no oscillator meaning, so the rendezvous is never run on them; the host's stability contract — the stable-clock feature bit and the record's stable-counter bit together — is the epoch evidence instead. Admission requires a fresh machine-stable snapshot through the secondary CPU's own lane: the boot CPU's stability cannot promote another CPU's per-CPU evidence, and a lane whose record tears mid-sample is simply not admitted. Successful membership is recorded in the same machine clock-epoch admission table as bare-metal rendezvous membership, with the unchanged-scale counter and synthetic system-time sample carried as host-stability evidence. Successful vCPUs therefore enter clock-refresh participation through one ownership table, while recording refusals such as an out-of-range dense CPU slot or a foreign clock epoch remain distinct from lane admission failures.
        """#)

        DocText("Steal time and preemption").docHeading(1).tocID("steal-time")

        DocText(#"""
        Steal-time records answer a scheduler question: how much time was this virtual CPU runnable while the host ran something else? The x64 and SBI records use versioned consistent copies; Arm PV_TIME uses its atomically stored count with revision and attribute validation. The preempted bit is evidence for contended-lock waiting, while the lifetime stolen total is accounting evidence. x64 registration is a validated per-vCPU MSR write; rv64 registration is a validated SBI STA shared-memory call whose wide address, full record extent, alignment, flags and completion evidence are composed before the architecture executes one ECALL.
        """#)

        DocText(#"""
        Arm uses the opposite memory-ownership shape. PV_TIME_ST is executed on the virtual CPU whose record is being discovered and the hypervisor answers with that CPU's host-supplied intermediate-physical address. The time package validates the machine shape and positive feature evidence before making that one HVC, preserves negative SMCCC completions exactly, and accepts an answer only when the sixteen meaningful bytes are naturally aligned for the atomic stolen-time count and fit inside the implemented IPA width. The resulting binding carries the vCPU identity, because the same hypercall made on another CPU would describe a different record. Unlike the guest-registered x64 and SBI formats, the Arm contract guarantees sixteen meaningful bytes rather than a guest-supplied 64-byte record.
        """#)

        DocText(#"""
        Those architectural contracts are joined as per-vCPU lanes rather than loose pointers. A lane setup first validates the scheduler's current-CPU evidence, then feature evidence, then placement, and only then executes the one architecture-specific registration or discovery operation. x64 and rv64 guest-registered memory also proves exact virtual-to-physical translation after shape validation and before the MSR or ECALL: a missing or mismatched mapping is a pre-mutation refusal, never a hidden registration of memory the lane will not read. A lane exists only after exact completion evidence: x64 requires enabled MSR readback, rv64 requires a successful SBI completion, and Arm requires a validated host IPA plus a successful translation of that IPA. The lane carries CPU identity and record format so a scheduler cannot charge one virtual CPU's theft to another or interpret the wrong payload layout. Arm preemption is explicitly unknown because DEN0057A has no preemption bit; it is never flattened into false evidence that the holder is running.
        """#)

        DocText(#"""
        Lane teardown is also lifetime evidence. x64 teardown writes the disabled steal-time MSR encoding on the current CPU and requires exact zero readback before the caller may unpin record memory; write refusal, readback uncertainty or a nonzero mismatch means the host-write lifetime is continuing or unknown. rv64 teardown emits the wide all-ones STA encoding once and preserves refusal. Arm memory is host-owned, so there is no guest unregister operation to imitate. Lane evidence itself carries the owning CPU together with tri-state preemption, so a waiter never has to reunite a Boolean payload with a separately stated CPU number.
        """#)

        DocText(#"""
        Accounting consumes only deltas after the accrual starts and is bound to the lane that supplied its baseline. If a coarse publication covers more stolen time than one scheduler interval, the remainder carries into later intervals. Ran plus stolen time therefore sums exactly to elapsed time, and stolen time is charged to no thread. A torn sample consumes no accrual state and returns explicit unavailability. Because the record is specified as a monotonic lifetime total, a backwards total is host-contract corruption: the accounting epoch terminates fail-closed instead of using wrapping subtraction to invent an enormous theft. Retaining the lane in the accountant makes cross-CPU continuation unrepresentable at the package boundary rather than merely forbidden in a comment.
        """#)

        DocText(#"""
        CPU-time clocks need a further composition boundary. `ThreadCPUTime` and `ProcessCPUTime` consume per-lane counter samples, but a paravirtual machine must not feed them the raw architectural counter: that counter can advance while the host runs another virtual CPU. The paravirtual charge lane therefore turns each serialized scheduler boundary into a nanosecond charge cursor. The cursor advances by exactly the host-run part of an interval whose whole occupancy was a chargeable thread; it does not advance for the stolen part or for an idle interval. The cursor's nominal frequency is one billion hertz, so existing process and thread accounting can consume it without inventing a conversion error.
        """#)

        DocText(#"""
        The scheduler still owns donation identity, process membership and transition serialization. The charge machine owns only the fixed lane table, exact CPU-slot identity and monotonic accounting baseline. A torn steal record consumes no interval, making the later retry cover the whole unconsumed elapsed time rather than guessing a division. Backwards monotonic evidence, a backwards host lifetime total and cursor exhaustion terminate the lane fail-closed. Idle time is not merely charged to a distinguished idle thread at this boundary: it never enters the cursor at all, so a later runnable thread cannot inherit it through a stale counter baseline.
        """#)

        DocText(#"""
        Scheduler transition ordering is part of that accounting contract. Ending a thread consumes the finishing interval as thread occupancy and then closes the exact process run token; beginning the next thread first consumes the scheduler or kernel handoff gap as idle and only then starts the incoming run. That means donation validation still belongs to `ProcessCPUTime` while host-time division still belongs to the charge lane. Neither side can be reordered: consuming the incoming run as thread time would charge scheduler work to it, while closing process accounting before consuming the charge boundary would use a cursor value for a different occupancy interval.
        """#)

        DocText(#"""
        Live CPU-time samples are coherent by construction. The thread helper supplies process accounting with the total consumed CPU time, not a raw per-lane cursor. The process helper uses one caller-supplied monotonic instant for every active vCPU in the process; otherwise two lanes observed at different host times would be combined as if they were one physical snapshot. Consumed time still travels through the run and lane validation already present in the process clock. A torn sample makes that sample unavailable, while corrupt lane evidence remains fail-closed.
        """#)

        DocText(#"""
        The same joined evidence feeds deep ThreadCpu and ProcessCpu timer projections. Deep publication receives the consumed CPU-time value, projects timer deadlines into Monotonic through the existing process/thread composition and repairs the lane comparator in the same lane serialization. Interrupt-safe forms put the charge-machine join inside the caller's mask/restore critical section, so sampling, deadline publication, comparator programming and hardware repair cannot interleave on the publishing CPU. Foreign-CPU forms instead preserve host sampling, projection publication and owner-kick evidence as one serialized operation and never write comparator hardware on the owner's behalf. The paravirtual composition does not replace the ordinary process-clock model; it supplies the counter evidence that model expects.
        """#)

        DocText("Directed hints and waiting policy").docHeading(1).tocID("waiting")

        DocText(#"""
        Kick and yield hints are architecture wire contracts. x64 uses rax with the kick target in rcx or yield target in rbx; aarch64 uses the Tarwin SMCCC vendor calls; rv64 uses Tarwin's SBI extension. Admission validates the target CPU before consulting feature evidence, and invocation makes at most one hypercall while preserving refusal as evidence.
        """#)

        DocText(#"""
        The spin policy is deliberately small. Machine-shape corruption is explicit. Lock-owner evidence binds the owner CPU to that same CPU's steal sample or records that no fresh sample existed; cross-CPU evidence cannot be represented. Only positive preemption yields to the holder immediately when yield exists — Arm's unknown preemption remains unknown. If the ordinary spin budget is exhausted and kick exists, the waiter may enter the paravirtual halt path because the matching wake facility exists. Otherwise it remains on the caller's architectural fallback. The policy does not own the lock, halt the CPU itself or retry failed hypercalls.
        """#)
    }
}
