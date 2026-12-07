import DocKit

/// DocKit conversion of `TS-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-115 — The x64 scheduling probe (tarwin-sched/tests/X64SchedulingProbe) runs the shared…", path: "tarwin/decisions/ts/ts-115-the-x64-scheduling-probe-tarwin-sched-tests-d76449df")
enum DecisionTS115TheX64SchedulingProbeTarwinSchedD76449DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 scheduling probe (`tarwin-sched/tests/X64SchedulingProbe`) runs the shared scenario on the local APIC in TSC-deadline mode, which QEMU offers only under hardware virtualization, so its time is the host's and not counted in instructions. Its clock is the time-stamp counter less the time KVM reports as stolen from the virtual CPU; the timer compare value adds that time back, and a timer interrupt that arrives before the probe's clock has reached the deadline, because time was stolen after the timer was armed, is armed again and is not delivered to the scenario. The probe does not run on a host that reports no stolen time (exit 77, as without KVM). When the host is itself a virtual machine, time the outer hypervisor takes is invisible to the guest; `run.sh` reads the host's own stolen time around each run and repeats a failed run, at most five in all, only if that counter moved. The counter's rate is the machine's report corroborated against the power-management timer, with the code the x64 deadline probe uses (`tarwin-time/tests/X64CounterRate.swift`). `tarwin-time/tools/X64Timer.swift kernel` prints only the kernel-facing veneer, because the architecture package's entry assembly already defines the `tarwin_local_*` routines.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The scenario bounds wake latency and release jitter at one millisecond and counts timer interrupts exactly. On a busy host a virtual CPU is off the processor for milliseconds at a time; measured against the raw counter, the probe passed one run in six on the eight-core machine the agents share, and what failed was the host, not the scheduler. Stolen time is what a guest is given to tell the two apart (section 23.7). Time taken above the host cannot be told apart by the guest at all, so there a failure is evidence only when the host lost none. The scheduler's decisions are held to the same checks deterministically on aarch64 and rv64; this probe adds the x64 machine boundary under `SchedulerHeart`: the TSC-deadline timer, the x2APIC interrupt path and the context switch.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1625, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
