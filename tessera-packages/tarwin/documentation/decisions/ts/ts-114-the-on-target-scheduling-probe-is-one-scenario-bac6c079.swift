import DocKit

/// DocKit conversion of `TS-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-114 — The on-target scheduling probe is one scenario and one platform file per architecture.…", path: "tarwin/decisions/ts/ts-114-the-on-target-scheduling-probe-is-one-scenario-bac6c079")
enum DecisionTS114TheOnTargetSchedulingProbeIsBAC6C079 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The on-target scheduling probe is one scenario and one platform file per architecture. `tarwin-sched/tests/SchedulingProbe/Scenario.swift` holds the threads, the measurements and every check, and reaches the machine only through a small set of functions (counter, interrupt mask, one-shot deadline, context preparation and switch, wait for interrupt) that `Aarch64SchedulingProbe/Platform.swift` and `Rv64SchedulingProbe/Platform.swift` supply, together with the architecture's exception and thread-work entry points. The rv64 probe runs on the supervisor timer through `setRvSstcDeadline`, under the machine-mode firmware of `tarwin-arch-rv64/tests/PreemptionProbe`, which supplies `stimecmp` and the other extensions the emulator lacks; that firmware does not pass the device tree on, so `run.sh` reads `timebase-frequency` from the device tree the emulator dumps and places the 32-bit cell in guest memory with the emulator's loader device.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12 and section 17.2 hold on every architecture, and section 34 asks for the same checks on each. A scenario copied per architecture would drift; with one scenario a bound that is tightened or a case that is added is tested on every architecture at once, and a port adds only the code that differs. The rate comes from the machine's own description rather than from a constant in the probe, as section 17.1 requires of the kernel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1624, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
