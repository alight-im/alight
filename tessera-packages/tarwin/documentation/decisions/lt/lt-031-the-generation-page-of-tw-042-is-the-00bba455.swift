import DocKit

/// DocKit conversion of `LT-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-031 — The generation page of TW-042 is the LibTessera shared page that follows the time page…", path: "tarwin/decisions/lt/lt-031-the-generation-page-of-tw-042-is-the-00bba455")
enum DecisionLT031TheGenerationPageOfTw04200BBA455 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The generation page of TW-042 is the LibTessera shared page that follows the time page: the second page of the region at the top of the user range (`GenerationPage.address(userRangeBits:pageSize:)`, the time page's address plus one page). It holds four little-endian 64-bit words, each read and written atomically (`GenerationPageLayout`): word 0 a sequence (zero before the first publication, odd while the kernel replaces the generation, otherwise even), word 1 the version `0x314E_4547_0000_0000`, words 2 and 3 the generation's low and high halves, both zero on a physical machine. `GenerationPage.current()` reads the words between two reads of the sequence, retries a bounded number of times while it is odd or changed, and answers nil for an unpublished page, another version or a replacement that outlasts the bound; `ThreadRandom` then draws nothing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.4 and TW-042 put the generation on a read-only page mapped into every process and Appendix A.2 gives the region, but neither states the page's place in it or its words, and no kernel package publishes it yet. The halves are the two words `Random.fill` returns with a seed (LT-005), so a seed and the page are compared without conversion. A sequence word makes a replacement of two words appear whole, as on the time page; a version word lets a later layout be refused instead of misread; failing closed keeps a reader from spinning on a page a stopped writer left odd.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2203, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
