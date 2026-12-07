import DocKit

/// DocKit conversion of `TS-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-037 — WaitPropagation.reclassify updates the stored donation class on a waiter's existing…", path: "tarwin/decisions/ts/ts-037-waitpropagation-reclassify-updates-the-stored-donation-9e0b91fb")
enum DecisionTS037WaitpropagationReclassifyUpdatesTheStoredDonation9E0B91FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `WaitPropagation.reclassify` updates the stored donation class on a waiter's existing edge without moving its owner or channel. Hosted thread QoS and realtime reclassification refreshes every active edge before recomputing transitive inherited classes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 propagates the waiter's scheduling context while it remains blocked. A waiter whose QoS changes during that wait otherwise leaves the owner permanently boosted at the old class or under-boosted at the new one; edge replacement cannot be used because the pending call, not the syscall layer, owns the edge lifetime.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 859, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
