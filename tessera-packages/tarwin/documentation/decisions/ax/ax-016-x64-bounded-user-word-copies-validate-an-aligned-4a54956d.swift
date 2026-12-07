import DocKit

/// DocKit conversion of `AX-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-016 — x64 bounded user-word copies validate an aligned nonzero word span entirely inside the…", path: "tarwin/decisions/ax/ax-016-x64-bounded-user-word-copies-validate-an-aligned-4a54956d")
enum DecisionAX016X64BoundedUserWordCopiesValidate4A54956D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 bounded user-word copies validate an aligned nonzero word span entirely inside the caller-supplied low-half user range before invoking the privileged STAC/CLAC access closure. A failed read zeroes every output word; a failed write does not roll back stores already completed, and LA57 widens only the explicit optional upper bound.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 requires exact user-range validation and faulting copy routines but does not define a shared iteration contract. Centralizing the arithmetic prevents overflow and partial-read publication at every syscall call site. Writes cannot be made atomic without shadow memory or transactional support, so the contract exposes failure while never misreporting a complete write.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1341, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
