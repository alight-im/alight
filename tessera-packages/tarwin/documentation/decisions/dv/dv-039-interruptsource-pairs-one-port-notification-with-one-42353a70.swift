import DocKit

/// DocKit conversion of `DV-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-039 — InterruptSource pairs one port notification with one complete: delivery before binding…", path: "tarwin/decisions/dv/dv-039-interruptsource-pairs-one-port-notification-with-one-42353a70")
enum DecisionDV039InterruptsourcePairsOnePortNotificationWith42353A70 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `InterruptSource` pairs one port notification with one `complete`: delivery before binding is outside the sequence, a second notification while one is pending is an explicit coalesced protocol anomaly, completion without a pending delivery is invalid, backend completion failure leaves the delivery pending for retry, and binding is single-shot. Moderation is either disabled or a coalescing pair with both nonzero interval and burst. MSI/MSI-X batches are exactly 1...2048 distinct handles.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§18.2 and 19.2 require mask-on-delivery/complete-to-unmask and per-slot vector allocation but do not define client-side sequencing or malformed-vector handling. The one-pending state machine follows directly from kernel masking and prevents both missed unmasking and double completion. Exact atomic vector batches match DV-015's no-partial-publication rule; nonzero paired moderation values avoid implementation-defined meanings of zero fields.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1147, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
