import DocKit

/// DocKit conversion of `MM-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-036 — File-fault access pattern is per object and forward-only: adjacent forward movement is…", path: "tarwin/decisions/mm/mm-036-file-fault-access-pattern-is-per-object-and-6056e871")
enum DecisionMM036FileFaultAccessPatternIsPer6056E871 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        File-fault access pattern is per object and forward-only: adjacent forward movement is sequential, a repeated forward stride larger than one is strided, and changing or backward movement is random. Readahead warms predicted cache positions through a read pin released immediately; it never installs an object lease or demand-resident entry. QoS and the reserve floor are fault-context inputs propagated through CPU and device fault composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.5 requires readahead sized by access pattern and QoS but does not define pattern inference or representation. Forward-only prediction is the only behavior justified by observed order, and immediate release follows MM-003's rule that readahead is opportunistic cache work rather than demand-resident memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 627, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
