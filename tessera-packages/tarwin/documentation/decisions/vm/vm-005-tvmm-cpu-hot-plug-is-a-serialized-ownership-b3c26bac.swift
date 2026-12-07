import DocKit

/// DocKit conversion of `VM-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-005 — tvmm CPU hot-plug is a serialized ownership protocol: backing is created before…", path: "tarwin/decisions/vm/vm-005-tvmm-cpu-hot-plug-is-a-serialized-ownership-b3c26bac")
enum DecisionVM005TvmmCpuHotPlugIsAB3C26BAC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm CPU hot-plug is a serialized ownership protocol: backing is created before firmware publication; firmware visibility is withdrawn before backing destruction; cancellation is possible only while visibility remains committed. CPU zero is the bootstrap anchor and is not removable. A backing whose destruction is uncertain is quarantined and its index is never reused. Operations are bound to the machine epoch and indexed directly rather than scanning the topology.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires CPU hot-plug but does not define failure atomicity. Publishing firmware first would expose a CPU with no backing, while destroying backing before withdrawal would leave the guest executing on reclaimed state. The ordering makes every failure retryable in a safe state; quarantine is the only conservative response to uncertain ownership.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1194, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
