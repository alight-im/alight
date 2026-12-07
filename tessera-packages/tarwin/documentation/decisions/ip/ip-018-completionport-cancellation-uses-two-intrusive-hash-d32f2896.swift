import DocKit

/// DocKit conversion of `IP-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-018 — CompletionPort cancellation uses two intrusive hash indexes embedded in the port slab…", path: "tarwin/decisions/ip/ip-018-completionport-cancellation-uses-two-intrusive-hash-d32f2896")
enum DecisionIP018CompletionportCancellationUsesTwoIntrusiveHashD32F2896 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `CompletionPort` cancellation uses two intrusive hash indexes embedded in the port slab: pending operations are chained by mixed completion key and by exact `(process, handle-name)` owner. Chains are insertion ordered, operations unlink exactly once when they finish or transition to cancellation, and bucket head/tail metadata survives slot recycling independently of the payload slot stored at the same index.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera cancellation is by key, while handle close/move cancellation is by owner; neither key nor owner is the operation's source object, so the existing per-object completion-order tails cannot find them. Scanning the slab would make cancellation cost rise with unrelated asynchronous work. Fixed intrusive chains preserve bounded memory and exact operation order without allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1395, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
