import DocKit

/// DocKit conversion of `RV-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "RV-005 — RevokingHandleTable.takeForKernel is the revocation-propagating form of HT-006's exact…", path: "tarwin/decisions/rv/rv-005-revokinghandletable-takeforkernel-is-the-revocation-4f1c5ff6")
enum DecisionRV005RevokinghandletableTakeforkernelIsTheRevocation4F1C5FF6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `RevokingHandleTable.takeForKernel` is the revocation-propagating form of HT-006's exact single-handle kernel move. A successful take reports `handleTransferred` exactly once after the table removes the name; wrong-object or missing-right refusal leaves both the publication and revocation evidence untouched. As with every transfer, already admitted operations are not close-cancelled: exact-name revalidation stops later admissions while their original completion ownership survives.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The batch kernel-move and channel/launch move edges already propagated transfer withdrawal, but process creation's exact bootstrap move is the single-handle form named by HT-006. Leaving it out of the revoking table made that critical process-creation edge representable only by bypassing the propagation wrapper or by using the batch move with a one-element array, splitting one logical edge into two implementations. Test: `RevokingHandleTableTests.testKernelTakeRevalidatesTheExactObjectAndUsesTransferWithdrawal`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 117, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
