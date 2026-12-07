import DocKit

/// DocKit conversion of `RC-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-025 — One aging epoch is atomic from the pressure thread's point of view (executeAgingEpoch)…", path: "tarwin/decisions/rc/rc-025-one-aging-epoch-is-atomic-from-the-pressure-cd69d7b2")
enum DecisionRC025OneAgingEpochIsAtomicFromCD69D7B2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One aging epoch is atomic from the pressure thread's point of view (`executeAgingEpoch`): resident pages age once through tarwin-mm's epoch halving, each compressed segment ages once through its intrusive age lists, and the pool directory's per-segment coldness summary is republished from the aged indexes before any later ladder decision reads it. An empty segment publishes coldest age 255, which victim selection already treats as no-candidate rather than as cold memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 requires aging of compressed memory but does not state how the resident and compressed halves compose. Aging only resident memory, or aging blocks without refreshing the directory summary swap ordering consults, are the two composition mistakes a split implementation invites; keeping the join in one function makes the epoch boundary explicit so evidence collection never halves twice and a non-epoch pass performs none of the work. Tests: `agingEpochHalvesCompressedBlocksAndPublishesDirectoryColdness`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3065, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
