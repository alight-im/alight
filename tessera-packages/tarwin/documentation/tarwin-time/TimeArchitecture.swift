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
        A clock starts from calibrated architectural-counter evidence. Firmware's stated frequency is evidence, not truth by convenience: where a second reference exists, boot calibration measures the counter against it and refuses deviations outside the admitted policy. ACPI compositions find the power-management or high-precision event timer from firmware tables and read it through the platform timer bus rather than assuming its presence. A machine that cannot produce the required evidence fails closed instead of inventing a frequency.
        """#)

        DocText(#"""
        Processor admission then has to prove that the counter is one synchronized epoch across CPUs. The counter rendezvous brackets peer samples twice, requires forward progress and rejects answers outside the accepted span. Without that evidence a per-CPU comparator may still exist, but it is not part of one machine clock and must not be programmed as though it were.
        """#)

        DocText("Machine epoch admission").docHeading(1).tocID("machine-epoch-admission")

        DocText(#"""
        The boot CPU does not measure its own membership: it defines the epoch by publishing the clock, so its evidence is the definition itself. Every other CPU joins through the two-round rendezvous, and the package owns the three things the wire protocol leaves open. Round pairs are owned by a per-exchange sequencer that can never repeat one, because the answering CPU serves each round at most once and a retried admission on reused rounds could never be answered. The outcome is exact per CPU: silence, skew outside the bracket, a counter that does not advance, an exhausted round space and an unsizable frequency are different machine states, not one failure. And the machine table records every concluded admission in fixed direct-indexed storage, so unmeasured, refused and admitted CPUs are distinct evidence at constant cost at any machine scale.
        """#)

        DocText(#"""
        The admission proof is epoch-bound evidence, not a capability. It names the CPU, the frequency it was measured in and how membership was established, and it exists only inside the counter epoch it was proven in: a clock restart discards the whole table with the epoch. Membership is stable within the epoch, so an admitted CPU cannot be re-recorded or downgraded by a later refusal, while a refused CPU can be retried and re-recorded because transient silence is not permanent evidence. Clock-refresh composition consumes the table directly when it selects rendezvous targets: a CPU without a proof does not share the epoch, so its lane and comparator cannot be repaired against the machine clock and it must never appear in a target list.
        """#)

        DocText(#"""
        The admission-driven rendezvous form is the ownership boundary for that selection. It requires the admission table and mailbox table to cover the same dense CPU-index space, requires the initiating CPU itself to be admitted, captures the admitted set only after the new generation has reserved the target scratch, and then follows the ordinary publication-first ordering. A busy start therefore cannot overwrite the target list an active generation is still polling, while a mismatch or unproven initiator mutates neither the clock nor a mailbox. Refused, unmeasured and foreign-epoch CPUs are structurally absent rather than merely filtered out by convention.
        """#)

        DocText(#"""
        A paravirtual machine uses the same ownership rule even when the host publishes a fractional conversion. Its scaling record is not rounded into an integer frequency: machine-stable scale/counter snapshots feed a synthetic nanosecond counter, and the x64 deep adapter converts compare words back through the exact inverse in the scale epoch it just proved. Clock reads, UTC seeding and comparator programming therefore share one interpretation of host evidence instead of three approximations.
        """#)

        DocText(#"""
        On aarch64 the virtual counter is architectural only when its per-CPU offset is exactly zero. Counter samples cannot prove that equality because virtual and physical reads are sequential; the privileged offset register is the evidence. Boot composition therefore proves or establishes zero through the architecture-supplied register operations before a virtual-counter deadline adapter may exist. A failed write or readback selects another clocksource or refuses CPU admission; it never manufactures a virtual epoch. rv64 applies the same evidence discipline to Sstc: firmware admission input must be corroborated on the owning hart by exact `stimecmp` write/readback before the comparator adapter exists.
        """#)

        DocText("Publication and the time page").docHeading(1).tocID("time-page")

        DocText(#"""
        Processes do not need a system call to read time. The kernel publishes clock snapshots through the read-only time page, with sequence discipline that lets a reader either obtain a consistent copy or retry. The writer is the only mutator; readers never lock the kernel clock. UTC is absent until the time service establishes it through the Clock resource, and readers see that absence explicitly rather than a fabricated zero epoch.
        """#)

        DocText(#"""
        UTC correction is continuity-preserving except for an authorized step. Slewing is bounded at 500 parts per million, and leap seconds are smeared over the specified window rather than introduced as a civil-time discontinuity inside the kernel. Suspend and resume are clock transitions: Monotonic does not advance over sleep, Boot advances by the independently measured sleep interval, and the architectural counter epoch is re-established before deadline evidence is trusted again.
        """#)

        DocText("Ownership boundary").docHeading(1).tocID("ownership-boundary")

        DocText(#"""
        The portable package deliberately does not know how a composition pins memory, masks interrupts or issues architecture instructions. Those are composition responsibilities supplied through closures or architecture adapters. What the package does own is ordering: mutation, publication and comparator repair are composed as one operation wherever a split sequence could leave stale evidence. This is why the deep-timekeeping surface, rather than every caller, carries interrupt-safe forms, migration preflight and remote-kick evidence.
        """#)
    }
}
