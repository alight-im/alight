import DocKit

/// DocKit conversion of `DV-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-075 — virtio-balloon free-page hinting uses the specification's optional pre-DONE release…", path: "tarwin/decisions/dv/dv-075-virtio-balloon-free-page-hinting-uses-the-specification-0b0ecc67")
enum DecisionDV075VirtioBalloonFreePageHintingUses0B0ECC67 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        virtio-balloon free-page hinting uses the specification's optional pre-DONE release only as an exact per-page operation gated by a successful caller-owned whole-page initialization write. Unknown, unaligned, already released or otherwise non-hinted pages never invoke the write; a failed write changes no ownership; success removes exactly that page while all other hints remain outstanding. The ledger keeps an insertion-ordered linked index beside the ownership map, so exact release and DONE cost only the pages they affect rather than unrelated memory, other hints or already released history. This supersedes DV-074's temporary rule that every hinted page always remain withheld until DONE.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DV-074 chose the smallest correct conservative rule because no initialization boundary existed. virtio explicitly permits release before DONE but requires initialization for every page released early; memory pressure during migration is exactly when withholding every free page is harmful. Making the memory owner's write an explicit fallible boundary preserves correctness without pretending the ledger can inspect a whole-page write, while the linked index prevents the practical release path from becoming a scan.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1667, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
