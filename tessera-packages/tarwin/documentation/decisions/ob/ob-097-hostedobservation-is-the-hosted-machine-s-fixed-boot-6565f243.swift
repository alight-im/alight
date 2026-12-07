import DocKit

/// DocKit conversion of `OB-097` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-097 — HostedObservation is the hosted machine's fixed-boot observation composition: it…", path: "tarwin/decisions/ob/ob-097-hostedobservation-is-the-hosted-machine-s-fixed-boot-6565f243")
enum DecisionOB097HostedobservationIsTheHostedMachineS6565F243 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedObservation` is the hosted machine's fixed-boot observation composition: it allocates and pins one `ProbeDispatcher` with slots for exactly the machine's CPUs, hook storage for the six kernel hook points plus a caller-reserved number of startup points, and page-aligned per-CPU trace rings, then constructs the `KernelObserver` over `HostedObserverPlatform`. Startup point registration is serialized by the composing kernel before publication; report paths allocate nothing and use the observer's own atomic hook and ring machinery. The composition exposes the dispatcher for the architecture port's helper-frame and trap-recovery questions and the ring regions for later trace-service Memory objects, but deliberately does not arm per-CPU probe instruction meters, which remain the kernel's boot action through `HostedCounters.armInstructionMeter`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The pieces existed separately and tests assembled them by hand, which left the exact CPU count, alignment, storage lifetime and dispatcher identity as composition-specific duplication. One hosted composition object makes those invariants testable without deciding the unrelated questions of a real kernel's boot allocator or of probe attachment authority. Hosted code may allocate; allocation is fixed at construction and no hot observation path depends on it. The behavioral test constructs the composition on a two-CPU hosted machine, proves distinct kernel hooks and bounded startup registration, independent mappable ring regions, quiescent dispatcher state, unattended-ring operation, and an exact context-switch record read back through the service-side view.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2901, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
