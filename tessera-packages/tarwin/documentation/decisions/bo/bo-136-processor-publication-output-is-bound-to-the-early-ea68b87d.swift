import DocKit

/// DocKit conversion of `BO-136` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-136 — processor-publication output is bound to the early-boot composition's evidence memory…", path: "tarwin/decisions/bo/bo-136-processor-publication-output-is-bound-to-the-early-ea68b87d")
enum DecisionBO136ProcessorPublicationOutputIsBoundToEA68B87D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        processor-publication output is bound to the early-boot composition's evidence memory before the controller's all-or-nothing write. The startup controller already proves output disjoint from its own inventory and startup-state scratch, but it cannot know the immutable handoff block, the immutable memory-map bytes, the usable-memory inventory artifact or the composition's admitted ACPI/device-tree inventory artifact; `EarlyBootComposition.publishProcessorPopulation` now computes exactly the entries the controller will write and refuses overlap of each as named pre-write evidence. A short, unrepresentable or misaligned publication buffer keeps the controller's unchanged local refusal because no composition overlap proof can be weaker than the write-shaping validation itself. The proof changes no machine or ordering state, writes nothing, and preserves all-or-nothing publication: a caller cannot destroy the handoff, memory inventory or processor-inventory authority in the act of publishing the machine those artifacts describe.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Publication scratch that overlaps the immutable handoff or inventory evidence would destroy the authority being published in the act of publishing it, and the startup controller cannot know the composition's artifacts, so the composition itself must prove disjointness as named pre-write evidence before the all-or-nothing write; a write-shaping failure stays the controller's local refusal because no composition proof may be weaker than the write validation itself (§6.7, with IM-044, BO-132 and BO-133).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 101, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
