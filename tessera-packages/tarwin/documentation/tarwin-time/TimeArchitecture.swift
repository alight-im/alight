import DocKit

/// Conceptual architecture of Tarwin's clocks, time page, UTC authority and
/// system-sleep behavior.
@DocPage(title: "Tarwin time architecture", path: "tarwin/time/architecture")
enum TarwinTimeArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's time package is the owner of clock meaning, not merely a collection of counter arithmetic. Architecture packages expose the counter and comparator hardware; the time package calibrates and synchronizes that hardware, defines the five clock domains compositions may publish, and supplies the exact arithmetic by which deadlines become comparator words. This separation keeps privileged instruction encoding out of the portable clock rules while keeping every conversion testable without a kernel boot.
        """#)

        DocText("Clock domains").docHeading(1).tocID("clock-domains")

        DocText(#"""
        Monotonic is time while the system is awake. It stops across system sleep, so a deadline or accounting interval that names Monotonic is not extended merely because the machine was suspended. Boot includes sleep and therefore names the machine's real elapsed timeline. UTC is wall-clock time and exists only after authorized evidence establishes it. ThreadCpu and ProcessCpu are execution-time clocks: they advance only while the corresponding scheduling subject consumes CPU time, with stolen virtual-CPU time charged to no thread.
        """#)

        DocText(#"""
        The domains are not interchangeable units with different labels. A timer stores the clock it was armed on, CPU-time deadlines are driven by accounting evidence, and UTC deadlines remain in UTC even though the architectural comparator operates in Boot time. Treating a projection as the object of ownership would make clock correction or migration rewrite user deadlines; Tarwin instead republishes projections while the original timer record remains exact.
        """#)

        DocText("Counter evidence").docHeading(1).tocID("counter-evidence")

        DocText(#"""
        A clock starts from calibrated architectural-counter evidence. Firmware's stated frequency is evidence, not truth by convenience: where a second reference exists, boot calibration measures the counter against it and refuses deviations outside the admitted policy. ACPI compositions find the power-management or high-precision event timer from firmware tables and read it through the platform timer bus rather than assuming its presence. On x64 the package owns the whole evidence join: CPUID leaf-presence decoding, ACPI reference discovery and reference calibration compose as one operation. Leaves 1, 15H and 16H are read only when the maximum basic leaf covers them, and hypervisor timing leaf 4000_0010H only when the hypervisor bit and hypervisor maximum cover it, so an absent leaf cannot become accidental evidence. Exact crystal-ratio or hypervisor frequency evidence is corroborated; nominal base frequency is measured and never promoted; malformed ACPI fails closed instead of reducing the machine silently to CPUID-only evidence. The deep clock-start composition first proves which logical CPU is executing those current-CPU operations, takes the origin counter only after calibration succeeds and carries that CPU beside the epoch, so measurement time is never part of the published Monotonic or Boot epoch, foreign-CPU evidence cannot become the boot epoch and calibration failure never leaves a half-constructed clock. A machine that cannot produce the required evidence fails closed instead of inventing a frequency.
        """#)

        DocText(#"""
        aarch64 and rv64 use the same ownership boundary rather than leaving their firmware contracts to boot code. The aarch64 start reads the architectural frequency register, establishes the per-CPU zero virtual-offset proof before any calibration counter sample, corroborates the exact report where a platform reference exists and validates current-CPU placement again before it samples the clock epoch. This allows the kernel's EL2 physical-counter composition and a process's virtual-counter view to name one clock without pretending that sequential counter samples proved equality, while a migration detected after calibration leaves the epoch unsampled rather than pairing proof from one CPU with an origin read on another. The rv64 start owns a bounded structural reader for exactly the `/cpus/timebase-frequency` property of firmware's flattened device tree: a zero tree address is absence that a second reference may still measure through, while a nonzero malformed, ambiguous or invalid tree fails closed rather than being reinterpreted as no evidence. rv64 also proves which logical CPU or hart is executing before firmware or counter access and again before the epoch sample, carrying that identity beside the clock. Calibration precedes the single origin sample on both architectures, so parser and measurement time never enter Monotonic or Boot.
        """#)

        DocText(#"""
        Processor admission then has to prove that the counter is one synchronized epoch across CPUs. The counter rendezvous brackets peer samples twice, requires forward progress and rejects answers outside the accepted span. Without that evidence a per-CPU comparator may still exist, but it is not part of one machine clock and must not be programmed as though it were.
        """#)

        DocText("Machine epoch admission").docHeading(1).tocID("machine-epoch-admission")

        DocText(#"""
        The boot CPU does not measure its own membership: it defines the epoch by publishing the clock, so its evidence is the definition itself. On bare metal every other CPU joins through the two-round rendezvous, and the package owns the three things the wire protocol leaves open. Round pairs are owned by a per-exchange sequencer that can never repeat one, because the answering CPU serves each round at most once and a retried admission on reused rounds could never be answered. The outcome is exact per CPU: silence, skew outside the bracket, a counter that does not advance, an exhausted round space and an unsizable frequency are different machine states, not one failure. A paravirtual secondary CPU joins through the host's stable-clock contract sampled on that CPU's own lane instead; raw virtual-counter samples have no oscillator meaning. Both evidence forms record successful membership in the same fixed direct-indexed machine table, so unmeasured, refused and admitted CPUs are distinct evidence at constant cost at any machine scale.
        """#)

        DocText(#"""
        The admission proof is epoch-bound evidence, not a capability. It names the CPU, the frequency it was measured in and how membership was established, and it exists only inside the counter epoch it was proven in: a clock restart discards the whole table with the epoch. Recording validates both bindings before mutation, so evidence measured on one CPU or in one frequency epoch cannot be copied into another CPU's slot. Membership is stable within the epoch, so an admitted CPU cannot be re-recorded or downgraded by a later refusal, while a refused CPU can be retried and re-recorded because transient silence is not permanent evidence. Clock-refresh composition consumes the table directly when it selects rendezvous targets: a CPU without a proof does not share the epoch, so its lane and comparator cannot be repaired against the machine clock and it must never appear in a target list.
        """#)

        DocText(#"""
        The admission-driven rendezvous form is the ownership boundary for that selection. It requires the admission table and mailbox table to cover the same dense CPU-index space, requires the initiating CPU itself to be an admitted participant, captures the participating admitted set only after the new generation has reserved the target scratch, and then follows the ordinary publication-first ordering. A busy start therefore cannot overwrite the target list an active generation is still polling, while a mismatch or unproven initiator mutates neither the clock nor a mailbox. Refused, unmeasured, foreign-epoch and withheld CPUs are structurally absent rather than merely filtered out by convention.
        """#)

        DocText(#"""
        Epoch membership is not the same as refresh participation. A CPU that is offline or otherwise quiesced may retain exact proof that it shares the counter epoch, but it cannot execute the lane repair a new clock generation would owe it. The admission table therefore carries a separate participation bit. CPU offline withholds the bit prospectively after every already-captured generation has been served or otherwise resolved by the offline serialization; it never edits an active ticket. CPU return is the opposite ordered composition: the returning CPU first refreshes its own lane and comparator from the current clock, and only then rejoins future captures. A transition started by a withheld CPU is refused before publication because its local lane evidence would be false.
        """#)

        DocText(#"""
        Timer evacuation is part of the same epoch discipline. A lane may move only to a CPU proven into the epoch and currently participating in clock refresh, because otherwise its deadlines would either use the wrong counter epoch or miss the next machine-wide repair. The offline composition therefore binds source-lane quiesce proof, complete destination capacity preflight, migration, external-source evacuation, comparator repair and refresh withholding into one ordered operation instead of treating them as independent hotplug chores. External ownership is clock-meaning-specific: UTC moves as UTC behind Boot projections, ThreadCpu and ProcessCpu move as consumed CPU time behind Monotonic retest projections, and ordinary Monotonic or Boot queues move only when queue clock identity and registration domain agree.

        A paravirtual machine uses the same ownership rule even when the host publishes a fractional conversion. Its scaling record is not rounded into an integer frequency: machine-stable scale/counter snapshots feed a synthetic nanosecond counter, and the x64 deep adapter converts compare words back through the exact inverse in the scale epoch it just proved. Clock reads, UTC seeding and comparator programming therefore share one interpretation of host evidence instead of three approximations.
        """#)

        DocText(#"""
        On x64 the TSC-deadline adapter carries exact per-CPU capability evidence. CPUID execution placement is part of the proof: leaf 1 must advertise x2APIC and TSC-deadline support, the extended invariant-TSC leaf must be present, and IA32_APIC_BASE must show the local APIC enabled in x2APIC mode on that same CPU. The proof is deliberately distinct from frequency calibration and from the cross-CPU rendezvous: invariant means the counter does not stop or change rate through power states on that CPU, not that all CPUs already share one epoch.

        On aarch64 the virtual counter is architectural only when its per-CPU offset is exactly zero. Counter samples cannot prove that equality because virtual and physical reads are sequential; the privileged offset register is the evidence. Boot composition therefore proves or establishes zero through the architecture-supplied register operations before a virtual-counter deadline adapter may exist. A failed write or readback selects another clocksource or refuses CPU admission; it never manufactures a virtual epoch. rv64 applies the same evidence discipline to Sstc: firmware admission input must be corroborated on the owning hart by exact `stimecmp` write/readback before the comparator adapter exists.
        """#)

        DocText("Publication and the time page").docHeading(1).tocID("time-page")

        DocText(#"""
        Architecture-specific clock start is not complete when a `SystemClocks` value exists. The machine clock composition binds that start to the fixed CPU admission table and the first verified time-page publication as one operation: the admission epoch frequency is taken from the published clock rather than restated by the caller, the boot CPU's epoch-definition membership is recorded beside the page, and architecture-owned CPU evidence is checked where it exists. Verification itself is a post-publication counter-read operation owned by the composition rather than a scalar the caller claims was fresh: the page is written first, then the verification closure samples the architectural or synthetic counter (or explicitly reports it unavailable) and the process-visible reader must answer before admission membership is recorded. x64, rv64, aarch64 and paravirtual starts carry their CPU evidence in the start object: x64 names the logical CPU on which CPUID, calibration and the epoch sample ran, rv64 names the logical CPU or hart whose placement evidence bracketed firmware parsing, calibration and the epoch sample, aarch64 requires the CPU named by the zero virtual-offset proof, and a paravirtual boot requires the vCPU whose registered lane supplied the stable snapshot. This closes the split in which boot code could publish one frequency while secondary CPUs were admitted into another epoch.
        """#)

        DocText(#"""
        Processes do not need a system call to read time. The kernel publishes clock snapshots through the read-only time page, with sequence discipline that lets a reader either obtain a consistent copy or retry. The writer is the only mutator; readers never lock the kernel clock. UTC is absent until the time service establishes it through the Clock resource, and readers see that absence explicitly rather than a fabricated zero epoch. The hosted boot timekeeper uses this same verified publication composition rather than a separate hand-joined page writer, so host testing exercises the ordering contract production boot depends on instead of a parallel implementation.
        """#)

        DocText(#"""
        UTC correction is continuity-preserving except for an authorized step. Slewing is bounded at 500 parts per million, and leap seconds are smeared over the specified window rather than introduced as a civil-time discontinuity inside the kernel. Suspend and resume are clock transitions: Monotonic does not advance over sleep, Boot advances by the independently measured sleep interval, and the architectural counter epoch is re-established before deadline evidence is trusted again. UTC timers keep their wall-clock deadlines through every one of those transitions; the queue's typed lane, machine-initiation and rendezvous service forms republish only the Boot projection before the owning comparator is repaired or a machine refresh is acknowledged. Initiation is typed both for the explicit target lists of pre-admission boot composition and for the ordinary epoch-owned machine forms.
        """#)

        DocText("Ownership boundary").docHeading(1).tocID("ownership-boundary")

        DocText(#"""
        The portable package deliberately does not know how a composition pins memory, masks interrupts or issues architecture instructions. Those are composition responsibilities supplied through closures or architecture adapters. What the package does own is ordering: mutation, publication and comparator repair are composed as one operation wherever a split sequence could leave stale evidence. This is why the deep-timekeeping surface, rather than every caller, carries interrupt-safe forms, migration preflight and remote-kick evidence.
        """#)
    }
}
