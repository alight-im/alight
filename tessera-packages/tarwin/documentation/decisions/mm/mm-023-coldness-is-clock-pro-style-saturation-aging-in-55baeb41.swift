import DocKit

/// DocKit conversion of `MM-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-023 — Coldness is clock-pro-style saturation aging in the page metadata slot: accesses set…", path: "tarwin/decisions/mm/mm-023-coldness-is-clock-pro-style-saturation-aging-in-55baeb41")
enum DecisionMM023ColdnessIsClockProStyleSaturation55BAEB41 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Coldness is clock-pro-style saturation aging in the page metadata slot: accesses set age 255, aging scans halve it, and compression candidates are exclusively owned unpinned anonymous/clone frames at or below the caller's cold threshold.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.6 compresses cold pages without prescribing an algorithm. Saturating-halving aging is allocation-free, bounded per frame and needs no epoch storage outside the existing fixed metadata; pinning and sharing are hard exclusions because compressed blocks in this model are private.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 614, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
