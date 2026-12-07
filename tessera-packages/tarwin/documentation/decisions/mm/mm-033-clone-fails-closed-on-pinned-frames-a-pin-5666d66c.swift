import DocKit

/// DocKit conversion of `MM-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-033 — Clone fails closed on pinned frames: a pin wires the frame for its owner DMA, and…", path: "tarwin/decisions/mm/mm-033-clone-fails-closed-on-pinned-frames-a-pin-5666d66c")
enum DecisionMM033CloneFailsClosedOnPinnedFrames5666D66C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Clone fails closed on pinned frames: a pin wires the frame for its owner DMA, and sharing the frame-level pin count with a clone that never took the pin would let the clone drop the owner wiring.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.3 pin ownership is per object operation, but the fixed model counts pins per frame; rejecting clone of pinned frames is the only composition that never lets a non-owner release DMA wiring.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 624, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
