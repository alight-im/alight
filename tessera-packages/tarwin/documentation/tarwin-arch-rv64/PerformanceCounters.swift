import DocKit

/// Conceptual documentation for rv64 hardware performance counters behind
/// Tarwin's performance sessions.
@DocPage(title: "rv64 performance counters", path: "tarwin/arch/rv64/performance-counters")
enum TarwinArchRv64PerformanceCounters {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin's PerformanceSession objects need three different kinds of evidence on rv64: exact SBI PMU event selection, ownership of programmable hpmcounters that can raise Sscofpmf overflow interrupts, and width-aware accounting that survives context switches and counter wraps. The architecture package supplies those pieces without owning session lifetime, process attribution, the Debug resource, call-chain capture or sample-ring publication. Those remain composition responsibilities.
        """#)

        DocText(#"""
        The fixed cycle and instret counters are never profiling counters. They cannot be given independent privilege-filtered event programs and they have no scountovf bit with which to report a sampling overflow. Firmware counters are excluded for the same architectural reason even when SBI can read them: they are outside the hpmcounter3...31 overflow namespace. A profiling counter is therefore always a programmable hardware hpmcounter discovered through SBI PMU counter information.
        """#)

        DocText("Events and privilege filtering").docHeading(1).tocID("events-privilege-filtering")

        DocText(#"""
        SBI event indices are twenty bits: a type in bits nineteen through sixteen and a type-specific code below them. The architecture surface exposes exact constructors for hardware general events, hardware cache events and raw v2 implementation events. Deprecated type-two raw events cannot be constructed. General and cache events always carry zero event data because every nonzero value is reserved; raw v2 validates the architectural fifty-six-bit mhpmevent payload boundary rather than letting upper control bits appear by accident.
        """#)

        DocText(#"""
        Cache events are encoded architecturally rather than as opaque integers. The cache target selects level-one data, level-one instruction, last-level, data or instruction TLB, branch predictor or NUMA-node state; the operation selects read, write or prefetch; the result selects access or miss. This keeps the PMU contract legible at the performance-session boundary while preserving the exact SBI word passed to firmware.
        """#)

        DocText(#"""
        Privilege filtering is evidence, not a hope. SBI explicitly permits firmware to ignore or broaden the mode-inhibit bits, so Tarwin requires a platform contract that they are exact together with mcounteren-shaped evidence that supervisor software may read the counter. Virtual-user and virtual-supervisor modes are always inhibited in host profiling programs: guest execution belongs to the hypervisor's accounting, and machine mode is firmware rather than the thread or process being measured. User-only, supervisor-only and user-plus-supervisor programs differ only in the architectural U and S inhibit bits.
        """#)

        DocText("Inventory and ownership").docHeading(1).tocID("inventory-ownership")

        DocText(#"""
        Firmware's logical PMU namespace may be sparse and may interleave firmware and hardware counters. Inventory probing therefore scans the reported namespace once, rejects reserved counter-info bits and duplicate hpm CSR aliases, and stores the logical index and width of each programmable hpmcounter in fixed inline tables. Later acquisition is a bounded walk of the twenty-nine possible hpmcounter identities; it does not rescan firmware history or allocate per session.
        """#)

        DocText(#"""
        Logical indices are windowed in every SBI start and stop transaction. Logical counter seventy is bit six of a mask whose base is sixty-four, not bit seventy of a machine word and not logical counter six. The counter object carries this translation through configuration, start, pause, overflow restart and release, which is what makes sparse firmware namespaces safe to admit.
        """#)

        DocText(#"""
        Overflow ownership is shared with the hard-lockup heartbeat and native-probe instruction meter through the package's three-mask ownership value. The watchdog and meter are singular lifetime reservations. Profiling counters are dynamic bits, acquired only after firmware configured the exact requested counter and its identity was re-read successfully, and released only after the counter is known not to be running. Overlap is never repaired by masking; it is a refusal.
        """#)

        DocText("Accounting and context switches").docHeading(1).tocID("accounting-context-switches")

        DocText(#"""
        hpmcounters may be narrower than sixty-four bits, but Tarwin admits only widths thirty-two through sixty-four to performance sessions, matching the architecture-neutral counter composition. Every read is masked to the counter's discovered width and widened by the forward modular distance from the previous same-hart checkpoint. A finite counter cannot distinguish an exact multiple of its modulus from zero, so the architecture does not pretend otherwise; periods may occupy at most the counter's upper half, exactly half included, and inconsistent modular evidence is reported instead of normalized. A zero-period program is counting-only, matching Tarwin's architecture-neutral selection contract. It still receives a half-width overflow checkpoint so a narrow counter folds its total before latency can alias a whole modulus, but that checkpoint is never published as a sampling boundary.
        """#)

        DocText(#"""
        Context-switch composition pauses a running counter with an SBI stop that preserves the hardware value, reads the final width-aware total and later resumes with start flag zero. No new initial value is loaded on resume, so counted work neither skips backwards nor is discarded. If the final read fails after the stop, the measurement is marked lost rather than published as a shorter but supposedly exact session.
        """#)

        DocText("Overflow draining").docHeading(1).tocID("overflow-draining")

        DocText(#"""
        Sscofpmf gives every hpmcounter a sticky overflow bit but only one shared sip.LCOFIP interrupt pending bit. Overflow handling is therefore split deliberately. The routed profiling owner first stops each overflowing counter and reads its exact width-masked value. Only after every counter in the routed mask is stopped does composition acknowledge the shared pending bit once. Restarting then reloads each counter. This ordering prevents the first counter's acknowledge from hiding simultaneous overflow evidence for another counter.
        """#)

        DocText(#"""
        A counter continues counting after it overflows. The architecture therefore treats sample progress as an event-count quantity rather than assuming one interrupt means exactly one period. If progress covers several period boundaries because interrupt handling was delayed, the stop account reports that exact number of elapsed event periods and carries the remainder into the reload value. This is not a claim that the hardware produced several sticky bits; it is exact accounting of the counted events that passed while the counter kept running.
        """#)

        DocText(#"""
        The reload value is the negated period plus the carried remainder, masked to implemented width. Events that occurred between overflow and interrupt handling consequently count toward the next period once, neither twice nor never. If the observed modular distance is smaller than the count required to overflow, at least one whole modulus or external reset was missed. That evidence is inconsistent: total still accumulates the observable forward distance, but the next period starts clean and composition must not present the session as uninterrupted exact measurement.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Host tests validate the SBI encodings, sparse inventory behavior, ownership exclusion, exact configure masks, windowed logical indices, session-width admission, exact half-width periods, counting-only checkpoints, width wrapping, pause and resume accounting, delayed-overflow period arithmetic, inconsistent evidence and release behavior at repeated counter scale. They are behavioral and parity tests against the SBI contract. The hard-lockup QEMU probe now shares its overflow interrupt with a production profiling counter, exercising ownership attribution, profiling stop, one shared acknowledge, restart, repeated overflow delivery and release on hardware counter registers. That probe is required evidence on a machine with an rv64 bare-metal toolchain and a counter-capable emulator; a host without either reports it as not run rather than as a pass.
        """#)

        DocText(#"""
        Sampling meaning remains composition policy. The architecture supplies the counter and exact event count at each overflow boundary; the performance-session owner chooses whether that boundary becomes a call-chain sample, which thread or process owns it and how frame-pointer and shadow-stack evidence are captured. Keeping those layers separate prevents a profiling policy bug from corrupting counter ownership and prevents counter firmware evidence from being weakened to fit a session convenience API.
        """#)
    }
}
