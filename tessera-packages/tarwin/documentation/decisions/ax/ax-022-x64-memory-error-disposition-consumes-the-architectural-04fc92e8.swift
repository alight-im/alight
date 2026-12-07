import DocKit

/// DocKit conversion of `AX-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-022 — x64 memory-error disposition consumes the architectural IA32_MCi_STATUS common bits…", path: "tarwin/decisions/ax/ax-022-x64-memory-error-disposition-consumes-the-architectural-04fc92e8")
enum DecisionAX022X64MemoryErrorDispositionConsumesThe04FC92E8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 memory-error disposition consumes the architectural IA32_MCi_STATUS common bits, Intel's complete compound memory-controller MCACOD shape (every channel and the ignored filter bit), or trusted AMD UMC bank evidence with a zero extended error code. MISC physical-address mode and an address LSB no coarser than 12 are required before a report is charged to one 4 KiB page; AMD deferred and poison bits are uncorrected containment evidence. EN is signaling evidence rather than validity, and corrected overflow does not discard the current valid report, while unknown ownership or an unlocatable uncorrected error panics.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 18.5 requires per-page corrected accounting, user-page termination and kernel panic but does not restate Intel/AMD MCA encodings. Recognizing only early probe channels would miss architectural memory errors, while guessing ownership of a coarse or absent address could terminate or retire the wrong page. The narrow boundary keeps platform bank discovery explicit and makes unclassified evidence fail closed rather than be cleared.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1417, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
