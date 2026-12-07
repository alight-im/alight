import DocKit

/// DocKit conversion of `EX-187` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-187 — The kernel copies the interaction token and the PickerOptions once and gives the service the copies.", path: "tarwin/decisions/ex/ex-187-the-kernel-copies-the-interaction-token-and-the-ac81c7cc")
enum DecisionEX187TheKernelCopiesTheInteractionTokenAC81C7CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel copies the interaction token and the `PickerOptions` once and gives the service the copies. Options are refused `InvalidArgument` when `rights` is zero or has a bit outside the rights mask, `lifetime` is above 2, `flags` has a bit above bit 1, a reserved word is nonzero, or one of the three buffers is longer than 4,096 bytes or outside the caller's address range; a set `startLocation` must be a Node of the caller. The service receives the options with the two handle fields cleared.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Validating one copy and forwarding another would let a second thread change the record in between. LibTessera 14.2 defines the fields and their ranges; it bounds none of the three texts, and 4,096 bytes is the bound EX-128 already gives a name.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 977, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
