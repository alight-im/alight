import DocKit

/// DocKit conversion of `BO-137` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-137 — processor-inventory output scratch is bound to the composition's existing evidence…", path: "tarwin/decisions/bo/bo-137-processor-inventory-output-scratch-is-bound-to-the-6205b629")
enum DecisionBO137ProcessorInventoryOutputScratchIsBound6205B629 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        processor-inventory output scratch is bound to the composition's existing evidence memory before discovery's first write. The ACPI and device-tree parsers already prove scratch shape locally, but they cannot know the immutable handoff block, immutable memory-map bytes, admitted usable-memory inventory or the other admitted processor-inventory artifact; `EarlyBootComposition` now validates the scratch's whole capacity against each because parsing may write any element before producing the smaller admitted count. Memory-inventory establishment is bound in the opposite direction as well, so its output cannot overwrite an inventory artifact admitted before the memory transition. Invalid scratch shape still reaches the parser unchanged for its exact local evidence, while every overlap refusal is pre-write, inert and named rather than a partially destroyed handoff or inventory authority.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Inventory parsing may use every element of caller scratch before producing its final count, so the whole capacity is write evidence: scratch overlapping the immutable handoff, the immutable map bytes or an already admitted inventory artifact would destroy the authority the inventory describes in the act of discovering it, and the parsers cannot know the composition's artifacts, so the composition itself must prove disjointness as named pre-write evidence while invalid scratch shape stays the parser's exact local refusal (§6.7, with BO-136, BO-132 and BO-133).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 105, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
