import DocKit

/// DocKit conversion of `TA-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-016 — Lifecycle admission's fixed memory charge includes one LifecyclePolicyProjectionRecord…", path: "tarwin/decisions/ta/ta-016-lifecycle-admission-s-fixed-memory-charge-includes-one-54f7a13d")
enum DecisionTA016LifecycleAdmissionSFixedMemoryCharge54F7A13D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle admission's fixed memory charge includes one `LifecyclePolicyProjectionRecord` of capacity for the process's scheduler/I/O publication, in addition to the lifecycle record, its two address-index nodes, the pressure record, one victim slot and the task-space registration. The projection table's capacity contract is one record per lifecycle process, so the reservation exists at admission even though the first standing drain installs into it later; termination removes the publication, while the capacity reservation is reversed with the rest of the fixed registration term at process detach.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TA-008 and TA-009 charged lifecycle and pressure registration storage, but the fixed projection capacity those standing applications publish into remained free kernel memory even though it exists for exactly the same per-process lifetime and is required to be at least lifecycle capacity. As with victim capacity, charging the reservation rather than active membership preserves fixed-pool allocation while making a full lifecycle admission accountable before any publication can escape. The admission-ceiling tests carry the projection stride in the same composed charge, so enforcement remains behaviorally exact rather than a literal layout assertion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3121, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
