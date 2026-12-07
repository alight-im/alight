import DocKit

/// DocKit conversion of `TH-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TH-004 — Multi-cluster thermal propagation uses the scheduler's compact frequency-cluster…", path: "tarwin/decisions/th/th-004-multi-cluster-thermal-propagation-uses-the-scheduler-s-948fa2d1")
enum DecisionTH004MultiClusterThermalPropagationUsesThe948FA2D1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Multi-cluster thermal propagation uses the scheduler's compact frequency-cluster numbers as direct fixed-slot indexes and is one two-phase round: every live cluster's frequency governor/actuator step is committed before any cluster's class enforcement is installed. A cluster whose composition cannot produce a frequency application is propagated as an unenforced zero ceiling; registration and removal are constant-time topology operations, propagation follows only the live-cluster list, and placement headroom lookup is the direct slot read of the newest decision.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 26.4 says the kernel caps cluster frequencies and then restricts work, but not how the ordering composes when several frequency clusters share one evaluated thermal state. Applying frequency everywhere before class enforcement anywhere prevents the first cluster in an enumeration from carrying restrictions while a later cluster has not yet received the earlier protective step. Compact cluster numbers are already the scheduler's frequency-domain contract, so using them as fixed indexes keeps per-CPU placement headroom reads constant without trusting a sensor- or topology-supplied sparse identifier. A missing composition path cannot be treated as success: zero ceiling and TH-001 escalation are the fail-closed form that protects hardware without changing the process-visible thermal state. Tests: `ThermalPropagationTests`; benchmark: `testPropagationCostDoesNotGrowWithClusterCapacity`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3047, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
