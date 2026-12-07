import DocKit

/// DocKit conversion of `RC-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-015 — The purgeable sweep covers the whole assigned volatile extent in one pass, capped at…", path: "tarwin/decisions/rc/rc-015-the-purgeable-sweep-covers-the-whole-assigned-volatile-ddb6072a")
enum DecisionRC015ThePurgeableSweepCoversTheWholeDDB6072A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The purgeable sweep covers the whole assigned volatile extent in one pass, capped at the candidates that exist (`purgeSweepPages`), while pinned volatile pages are skipped exactly as tarwin-mm's `PurgeState` decides.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Volatile pages cost nothing but re-creation when wrong, so unlike compression or swap there is no write-out cost to amortize and no reason to slice the sweep. Pinning remains use by a device or copy, and dropping pinned contents would corrupt that user rather than reclaim memory.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2963, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
