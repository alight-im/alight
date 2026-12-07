import DocKit

/// DocKit conversion of `TS-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-007 — Publish clocks through a versioned ten-word little-endian time page with an odd/even…", path: "tarwin/decisions/ts/ts-007-publish-clocks-through-a-versioned-ten-word-little-f1eec878")
enum DecisionTS007PublishClocksThroughAVersionedTenF1EEC878 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Publish clocks through a versioned ten-word little-endian time page with an odd/even sequence guard, and place the first user mapping at the top-aligned 64 GiB boundary of a 47-bit user address space.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 17.1 requires a syscall-free time page but does not define a kernel/user layout or address; atomic publication and bounded retries need an explicit format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 544, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
