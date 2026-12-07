import DocKit

/// DocKit conversion of `EX-094` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-094 — Multi-queue input staging is lane-based rather than one global FIFO.", path: "tarwin/decisions/ex/ex-094-multi-queue-input-staging-is-lane-based-rather-2ce6164d")
enum DecisionEX094MultiQueueInputStagingIsLane2CE6164D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Multi-queue input staging is lane-based rather than one global FIFO. A hardware frame carries its arrival queue; frames whose TCP or UDP tuple can be proven are reclassified into the lane selected by the interface's registered Toeplitz key, while non-transport, fragmented, malformed or checksum-invalid frames stay on their arrival lane for the ordinary input chain to judge. Each logical lane is FIFO and lanes drain in persistent round-robin order. A missteered transport frame still joins its flow's hash lane.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 21.4 requires receive-side scaling but does not define software input ordering. Flow affinity is the purpose of RSS, so the hash lane must override arrival metadata for proven transport tuples; without that, one hardware missteer can reorder a flow. Independent lanes cannot fairly share one strict submission FIFO without head-of-line blocking, while reordering independent flows is already permitted by the network. Round-robin is the smallest ordering that preserves per-flow FIFO without giving one hardware queue permanent priority.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 786, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
