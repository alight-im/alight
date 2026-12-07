import DocKit

/// DocKit conversion of `RC-020` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-020 — A victim-emptying compressed-pool pass (executeCompactionPass) attempts at most 32…", path: "tarwin/decisions/rc/rc-020-a-victim-emptying-compressed-pool-pass-02d18f91")
enum DecisionRC020AVictimEmptyingCompressedPoolPass02D18F91 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A victim-emptying compressed-pool pass (`executeCompactionPass`) attempts at most 32 blocks, chooses candidates only from the victim byte shard's occupant list, and records attempted identities in fixed inline storage so a refusal is never retried within that pass. Moving a block preserves its compressed identity; the pass therefore reports bytes moved but has no owner-retargeting list. `compactionWorkRemains` is true when the budget ended the scan or any candidate refused the chosen target.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 requires compaction of fragmented compressed segments but does not define how a bounded pass walks a victim without rescanning or allocation. The byte-shard occupant index added in RC-019 is already exact victim evidence; fixed attempt recording makes the pass proportional to the compactor quantum rather than victim history and preserves refusal evidence for target selection. Tests: `compactionPassEmitsBoundedVictimMovesWithoutIdentityRetargeting`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3060, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
