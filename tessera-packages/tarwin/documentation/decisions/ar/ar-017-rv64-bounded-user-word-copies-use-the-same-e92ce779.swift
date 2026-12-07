import DocKit

/// DocKit conversion of `AR-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-017 — rv64 bounded user-word copies use the same span and fault-result contract as x64…", path: "tarwin/decisions/ar/ar-017-rv64-bounded-user-word-copies-use-the-same-e92ce779")
enum DecisionAR017Rv64BoundedUserWordCopiesUseE92CE779 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 bounded user-word copies use the same span and fault-result contract as x64: aligned nonzero words wholly inside the selected Sv48 or Sv57 low-half user range, all outputs zeroed after a read fault, and no false rollback or success after a write fault. The access closure is the privileged `sstatus.SUM` instruction boundary.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 names `sstatus.SUM` but leaves iteration and overflow arithmetic unspecified. Sharing the x64 contract where the architectures agree keeps syscall behavior portable, while carrying Sv57 explicitly prevents a serializer from silently rejecting valid optional-mode addresses or treating them as valid in Sv48.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1342, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
