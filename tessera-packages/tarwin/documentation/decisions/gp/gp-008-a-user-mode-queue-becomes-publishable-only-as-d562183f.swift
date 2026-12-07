import DocKit

/// DocKit conversion of `GP-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-008 — A user-mode queue becomes publishable only as a submission/completion pair after the…", path: "tarwin/decisions/gp/gp-008-a-user-mode-queue-becomes-publishable-only-as-d562183f")
enum DecisionGP008AUserModeQueueBecomesPublishableD562183F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A user-mode queue becomes publishable only as a submission/completion pair after the independent ring proofs are composed. Pair validation requires the same charged process, context, device and live slot epoch, a doorbell only on the submission half, and disjoint queue byte ranges whenever both halves use the same unique allocation or registered aperture object. Distinct allocation identities are distinct backing because aliases share one allocation identity.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Ember.md section 29.4 defines the queue as a pair and section 30 requires aliasing resources to be rejected, but does not state where the two direction-specific composition proofs meet. Validating at pair publication closes the hole in which independent valid rings overlap each other, without scanning unrelated queues or trusting writable ring bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1281, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
