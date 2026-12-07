import DocKit

/// DocKit conversion of `LD-103` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-103 — A validated initializer plan borrows the authenticated .tirinit bytes and decodes one…", path: "tarwin/decisions/ld/ld-103-a-validated-initializer-plan-borrows-the-authenticated-492d3eda")
enum DecisionLD103AValidatedInitializerPlanBorrowsThe492D3EDA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A validated initializer plan borrows the authenticated `.tirinit` bytes and decodes one fixed-size record at each invocation instead of copying records into allocated memory. The process/image owner must keep the authenticated image backing pinned and immutable for the plan's lifetime, the same backing lifetime required for later authenticated page-in.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires initializer order but does not define the invocation plan's storage. Copying a record list whose length comes from the image would allocate proportionally to image input inside the kernel, contrary to §8.2; the signed bytes already carry the records in immutable form, so borrowing them is the narrowest fixed-storage representation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1455, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
