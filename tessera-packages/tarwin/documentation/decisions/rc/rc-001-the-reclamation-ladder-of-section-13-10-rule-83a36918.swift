import DocKit

/// DocKit conversion of `RC-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RC-001 — The reclamation ladder of section 13.10 rule 3 is four rungs in a fixed order —…", path: "tarwin/decisions/rc/rc-001-the-reclamation-ladder-of-section-13-10-rule-83a36918")
enum DecisionRC001TheReclamationLadderOfSection1383A36918 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The reclamation ladder of section 13.10 rule 3 is four rungs in a fixed order — volatile purgeable pages, clean file-backed pages of the unified cache, compression of cold anonymous pages, write-out of the compressed pool's coldest segments to swap — and jetsam is reached only when every rung is empty (`tarwin-mm/reclaim`, `nextRung`, `reclamationExhausted`). Clean file pages sit between purging and compression, cheapest-first: a clean page costs one re-read from storage while a compressed page costs a decompression at every touch forever after. Swap is never selected on a device class section 13.7 forbids, however many cold segments the pool holds, and on such a device swappable memory does not count as a means of reclamation when jetsam is decided.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Rule 3 named "purging, compression, swap where allowed" as the means without fixing their order relative to the file cache, and without saying what a rung's exhaustion means. The file cache is unified with memory objects (section 13.3), so evicting a clean page is a means of reclamation the rule's list does not mention but cannot exclude; ordering it by cost keeps the cheapest memory serving the longest. Counting swappable memory as a means on a swapless device would suppress jetsam forever while memory the device cannot use sits cold.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2939, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
