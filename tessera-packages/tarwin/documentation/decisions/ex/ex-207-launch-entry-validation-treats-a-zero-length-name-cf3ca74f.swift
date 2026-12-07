import DocKit

/// DocKit conversion of `EX-207` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-207 — Launch entry validation treats a zero-length name or startup-entry list as no user…", path: "tarwin/decisions/ex/ex-207-launch-entry-validation-treats-a-zero-length-name-cf3ca74f")
enum DecisionEX207LaunchEntryValidationTreatsAZeroCF3CA74F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Launch entry validation treats a zero-length name or startup-entry list as no user access and therefore valid at any address; nonzero spans must lie wholly inside the caller range before copying. Only startup tags 9...11 (standard input, output and error) and tags at or above 4096 may come from the parent. A startup-entry rights value of zero passes the handle unchanged; any nonzero mask intersects with the parent's rights and can only narrow them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera names the exact 16-byte entry, parent-suppliable tag ranges and rights narrowing behavior but not empty-span validation. Applying the kernel's existing user-buffer rule prevents a zero-length name from depending on an otherwise unused address. Tag validation happens on the copied bounded snapshot before handles move, so a user thread cannot change the validated authority after the fact.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3020, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
