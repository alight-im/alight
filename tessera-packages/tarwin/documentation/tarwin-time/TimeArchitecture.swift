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
