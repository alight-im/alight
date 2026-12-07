import DocKit

/// DocKit conversion of `BO-139` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-139 — The x64 secondary-entry trampoline page is admitted composition evidence before any x64…", path: "tarwin/decisions/bo/bo-139-the-x64-secondary-entry-trampoline-page-is-admitted-735e1b64")
enum DecisionBO139TheX64SecondaryEntryTrampolinePage735E1B64 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 secondary-entry trampoline page is admitted composition evidence before any x64 publication or startup drive. `EarlyBootComposition.admitX64TrampolinePage` requires the architectural shape — nonzero, 4 KiB-aligned and below 1 MiB — and requires the page wholly inside exactly one admitted usable-memory-inventory region. Admission is one-shot, inert and consumes no drive attempt; publication and both x64 startup transactions require the artifact after controller identity validation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Both x64 startup transactions release a secondary onto one copied real-mode page, but architectural shape alone does not prove ownership. Because immutable handoff objects are covered by non-usable memory at admission, whole containment in one usable region is complete evidence that the copy cannot overwrite the boot-information block, memory map, boot set, kernel image, event log or firmware table, while memory outside or straddling usable regions is not the boot allocator's to write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 76, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
