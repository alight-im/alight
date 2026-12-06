import DocKit

/// Conceptual architecture of Tarwin scheduling: the portable scheduler core,
/// its machine boundary and the evidence class of each implementation layer.
@DocPage(title: "Tarwin scheduler architecture", path: "tarwin/sched")
enum TarwinSchedulerArchitecture {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin scheduling is split into four narrowly owned layers so policy remains portable, machine register mechanics remain in architecture ports and kernel locking remains outside the allocation-free core. `tarwin-sched` contains the portable mechanisms of Tarwin.md section 12: per-CPU run queues, QoS dispatch, deadline admission, WorkIntervals, QoS propagation, SMP placement, balancing, frequency and idle governors, lazy extended-vector masks, preemption measurement and scheduler self-measurement. It is kernel code but deliberately does not know spin-lock ownership, architecture registers or a concrete thread object.
        """#)

        DocText(#"""
        `tarwin-sched/sched-kernel` composes those mechanisms as a kernel runs them. One scheduler lock serializes every run queue, timer queue, placement operation, frequency pass, thermal reaction and migration decision. The lock is held across a context switch: the outgoing thread's machine frame is saved before another processor can restore it, and the thread that resumes releases the lock. Every change to a remote run queue is paired with a reschedule interrupt. The composition is tickless; a processor's comparator or deep-timer deadline source is programmed only for the earliest concrete scheduler wake.
        """#)

        DocText(#"""
        `tarwin-sched/energy` is the power-aware half of the same policy. It normalizes firmware performance-state tables without floating point, forms coordinated frequency domains, ranks placement classes with exact per-state energy evidence, measures heterogeneous cluster utilization by invariant work capacity and applies thermal pressure in the section 26.4 order: frequency first, then class runtime restrictions. It does not own sensors, device drivers or the power resource; those remain in `tarwin-power` and platform enumeration.
        """#)

        DocText(#"""
        `tarwin-sched/ports` joins the portable register-state contracts to the real architecture rules. SVE and SME on aarch64 and AMX on x64 are saved, restored, enabled and released through pinned kernel storage. The kernel floating-point bracket is composed on every target through a machine adapter that validates the per-CPU lane depth and forwards the scheduler-selected nesting frame without disturbing the machine's thread frames, accounting, idle or tracing. The scheduler owns only state truth and ordering; the port owns access-control state, register-copy ordering and machine-dependent geometry. `tarwin-sched/hosted` is the macOS user-mode machine composition used for development evidence; it is not a native target port and must never be read as hardware acceptance.
        """#)

        DocText("Ownership boundaries").docHeading(1).tocID("ownership-boundaries")

        DocText(#"""
        The scheduler core never allocates while running. Memory for run queues, placement-board cells, timer slots, wait-propagation edges, deadline ledgers, lazy-vector areas and coordinator tables is pinned by the composition before the first thread enters. Public entry points validate geometry before publishing state and fail closed rather than saturating capacity, frequency, energy or deadline arithmetic. Exact integer and wide fixed-point arithmetic is used where firmware or accounting evidence can exceed 64 bits.
        """#)

        DocText(#"""
        Kernel composition owns identity and object lifetime. It embeds one `KernelSchedulerThread` in every thread object, supplies job, feature, demand and reservation facts at every placement decision, owns timer objects and direct waits, settles WorkInterval object hooks under the scheduler lock and reports a contradiction through `KernelSchedulerFault` rather than continuing on untrusted state. The scheduler does not manufacture missing ownership: a nil record, unreadable clock, refused timer or impossible processor is a fault, never a silent fallback.
        """#)

        DocText(#"""
        The architecture or hosted machine owns the counter, interrupt mask, one-shot timer or deadline-center hardware, inter-processor interrupt, machine-frame switch, idle entry, frequency actuator and lazy-unit register operations. The portable scheduler may choose policy but may not issue architecture instructions. Conversely the machine may expose facts and complete requested transitions but may not invent a scheduling class, reservation, job or thermal state.
        """#)

        DocText("Evidence discipline").docHeading(1).tocID("evidence-discipline")

        DocText(#"""
        Hosted tests prove behavioral composition on macOS virtual CPUs. Embedded compile and kernel-profile gates prove that the scheduler, energy coordinator, kernel composition and ports remain allocation-free Embedded Swift for aarch64, x64 and rv64; they do not link or boot a kernel. QEMU probes prove instruction-set and multiprocessor behavior on emulated machines, not physical-processor performance. Reference-device acceptance remains the later conformance gate and is never inferred from any of these development surfaces.
        """#)
    }
}
