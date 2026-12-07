import DocKit

/// Conceptual contract for architecture ports, lazy vector state and the
/// validation surfaces that evidence scheduler behavior.
@DocPage(title: "Tarwin scheduler ports and validation", path: "tarwin/sched/ports-validation")
enum TarwinSchedulerPortsValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Architecture ports implement the portable lazy-vector contract without moving register policy into the scheduler. The scheduler tracks a mask of units the thread has used and asks the machine to save, restore, enable or release exactly those units. It never knows SVE predicate layout, SME streaming state or x64 tile configuration. A port that does not implement a unit reports that fact; the scheduler does not pretend the unit exists.
        """#)

        DocText(#"""
        The same port package wires the kernel floating-point bracket to the architecture lanes. `KernelFloatingPointMachine` leaves thread-frame ownership, CPU accounting, idle, tracing and measurement in the composition's machine while forwarding the scheduler-selected nesting depth to `ArmKernelFloatingPointLane`, `X64KernelFloatingPointLane` or `Rv64KernelFloatingPointLane`. Construction requires at least the scheduler's fixed eight frames per CPU. A later lane refusal is sticky composition-corruption evidence, because the void scheduler hook cannot pretend that user floating-point state was saved or restored. rv64 has no lazy vector unit in Tarwin's contract, but it does have this eager floating-point/vector bracket boundary.
        """#)

        DocText(#"""
        aarch64 keeps user FP/SIMD state eager and SVE or SME state lazy. Access control is changed only when a thread is enabled or released, save areas are pinned before use and restore order preserves the architectural exception and streaming-mode invariants. x64 owns the XSAVE component mask and AMX tile state. A unit that expands architectural state is enabled only after the matching pinned area exists, and a released unit is removed from the active mask before its storage can be reused.
        """#)

        DocText(#"""
        `LazyVectorComposition` is the machine-wide boot boundary for that storage. A target supplies at most one pinned backing slab, descriptor span, record span and bank-state word for each unit it actually has; omitting a unit is the exact representation of absence, and an empty input is the exact composition of a machine with no lazy units. The composer derives the aligned fixed slot plan, proves every memory role disjoint with overflow-checked address arithmetic and only then populates descriptors and initializes intrusive banks. It allocates nothing itself, so composition cost is the unavoidable one-time cost of initializing pinned slot bookkeeping, independent of CPU count. Duplicate unit evidence, invalid geometry, undersized bookkeeping, misaligned backing or overlapping memory rejects the whole generation rather than leaving a partial bank that later first-use traps could trust.
        """#)

        DocText("Portability boundary").docHeading(1).tocID("portability-boundary")

        DocText(#"""
        `TarwinSched`, `TarwinSchedEnergy`, `TarwinSchedKernel` and the ports must compile as freestanding Embedded Swift without heap allocation for aarch64-none, x64-none and rv64-none. The check modules instantiate generic code over fixed machine types because compiling a generic module alone proves nothing about the specialized code a kernel receives. Compiler SIL is then checked by `tarwin-kernel-check` for forbidden context assumptions and for unsafe operations whose invariant is missing. These gates are compile and profile evidence; they do not claim linker, boot or hardware correctness.
        """#)

        DocText(#"""
        The energy gate instantiates the same coordinator operations a cluster pass uses: frequency selection, capacity-weighted frequency selection, thermal pressure, capacity-weighted thermal pressure, placement-environment publication, normalized performance-state construction, exact state-content class construction, board member selection and section 26.5 accounting-model construction, validation and exact lookup. It therefore covers the generic machine and frequency-hardware boundaries as well as the allocation-sensitive table, class and process-energy evidence algorithms. It is compile-only by design and must not be weakened into a hosted-only mock test.
        """#)

        DocText(#"""
        The ports gate instantiates the kernel floating-point machine twice on each target: once over a fixed model bracket so every forwarded operation is specialized, and once over that target's production lane so the architecture conformance and adapter generic are compiled together. It instantiates whole-machine lazy-vector memory composition over caller-supplied pinned buffers, including overlap validation, descriptor population and bank construction. It also instantiates the scheduler idle table and production idle lane of the target: PSCI state resolution and WFI fallback on aarch64, SBI hart-suspend resolution and WFI fallback on rv64, and HLT, MONITOR/MWAIT, ACPI port and local-timer-retention fallback decisions on x64. On rv64 this gate is also what prevents the port package from degenerating into an empty target: the rv64 architecture dependency, production lane conformance and adapter instantiation are all required before the target can compile.
        """#)

        DocText("Behavioral evidence").docHeading(1).tocID("behavioral-evidence")

        DocText(#"""
        Hosted tests exercise observable scheduler behavior: dispatch order, migration, deadlines, sleeps, wake interruptions, balancing, frequency requests, exact pending-frequency application at scheduler-pass boundaries, thermal ordering, WorkInterval propagation, exact wake-energy ranking in wake and balancing, and class separation, direct waits, process-energy accounting and vector save or restore masks. Scale tests use machine populations large enough that linear scans and unbounded critical sections would be visible as behavior, not merely as source-code style. Parity tests compare independent or reference implementations only where an independent contract exists.
        """#)

        DocText(#"""
        QEMU probes supply machine-level evidence for architecture instructions, exception masks and multiprocessor inter-processor behavior. The SMP scheduling probe uses the production placement contract rather than a pinning side channel for its preemption case: only one synthetic CPU publishes the feature bit its two spinning threads require, so idle pull, wake migration and balancing all have a hard reason to keep the pair together. The probe then counts direct context switches between the two with the outgoing thread still runnable. Mutual progress alone would not prove same-processor preemption; those events do, subject to the emulator boundary. Their result is narrower than their appearance: emulation proves the encoded operation and test protocol, not timer calibration, power draw, cache behavior, firmware tables or reference-device performance. A probe result must therefore be described as emulated machine evidence.
        """#)

        DocText("Evidence that is not yet acceptance").docHeading(1).tocID("evidence-not-acceptance")

        DocText(#"""
        Nothing in this subsystem substitutes macOS hosted behavior, QEMU or compilation for the conformance results required of a shipping kernel. Reference-device acceptance still needs native boot, firmware-enumerated topology and power tables, measured wake latency, deadline behavior under interference, frequency-transition evidence, energy measurement, thermal response and long-run multiprocessor stress. Until those runs exist, every document and report must call the present evidence development evidence and must not round it up to hardware acceptance.
        """#)

        DocText(#"""
        A validation gap is therefore handled in one of two honest ways. Either implement the missing gate or test in the owning subsystem, or document the absent evidence as absent. A mock may compose production code for behavioral development, but it must not be given a name or summary that implies physical machine proof.
        """#)
    }
}
