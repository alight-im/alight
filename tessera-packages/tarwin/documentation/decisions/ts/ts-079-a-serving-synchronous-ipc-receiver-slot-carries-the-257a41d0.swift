import DocKit

/// DocKit conversion of `TS-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-079 — A serving synchronous-IPC receiver slot carries the reverse link to the caller…", path: "tarwin/decisions/ts/ts-079-a-serving-synchronous-ipc-receiver-slot-carries-the-257a41d0")
enum DecisionTS079AServingSynchronousIpcReceiverSlot257A41D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A serving synchronous-IPC receiver slot carries the reverse link to the caller scheduling slot currently executing its machine thread. The forward executor link remains the authority for machine-frame identity, while reply/revoke validation requires both links to agree; the reverse link is cleared before either half of the donation is restored. Operations addressed to the server machine thread use the exact reverse link rather than scanning resident slots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.5 requires synchronous IPC to execute the server on the caller's scheduling context, but does not specify how kernel blocking operations addressed to the architectural server thread find that donated context. A scan made every server sleep/wake proportional to unrelated resident threads on the hot IPC path. The relationship is one-to-one for the lifetime of one donation, so intrusive bidirectional links are exact, fixed-storage and no-allocating.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1440, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
