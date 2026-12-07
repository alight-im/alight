import DocKit

/// DocKit conversion of `OB-088` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-088 — The trace service owns the writing end of the user-trace enable bitmap…", path: "tarwin/decisions/ob/ob-088-the-trace-service-owns-the-writing-end-of-4ad31c00")
enum DecisionOB088TheTraceServiceOwnsTheWriting4AD31C00 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The trace service owns the writing end of the user-trace enable bitmap (`UserTraceEnableBitmap`): one shared read-only page of 8 to 16,384 power-of-two bytes, written only as atomic 64-bit words. A category's bit is the same folded 64-bit FNV-1a hash LibTessera reads. The service keeps one fixed `UInt16` reference per bit in its own storage: colliding categories and overlapping recordings remain enabled until the last disable, an unmatched disable changes nothing, and a full count fails instead of wrapping.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §20.1 requires a shared-page bitmap whose disabled check costs one load, while Tarwin.md §28.2 makes the trace service the consumer that decides what is recorded. The reader existed but no service-side writer did. Hash collisions cannot be removed from a fixed bitmap, so reference counts preserve the required direction of error: a collision may over-enable, never disable a category still requested. Fixed caller-provided storage keeps the operation usable in no-allocation service machinery.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 478, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
