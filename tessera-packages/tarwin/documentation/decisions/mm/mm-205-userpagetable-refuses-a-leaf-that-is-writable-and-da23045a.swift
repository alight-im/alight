import DocKit

/// DocKit conversion of `MM-205` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-205 — UserPageTable refuses a leaf that is writable and executable, re-verifies a large-page…", path: "tarwin/decisions/mm/mm-205-userpagetable-refuses-a-leaf-that-is-writable-and-da23045a")
enum DecisionMM205UserpagetableRefusesALeafThatIsDA23045A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UserPageTable` refuses a leaf that is writable and executable, re-verifies a large-page proof against the entries (all present, physically consecutive, aligned, of identical rights) before merging, and never reads, changes or releases root entries above the user range.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 13.6 and section 25.2.1 forbid writable executable user memory; a stale proof must not create a translation that maps other frames; on x64 and rv64 the upper half of every root is the kernel's shared half.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1714, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
