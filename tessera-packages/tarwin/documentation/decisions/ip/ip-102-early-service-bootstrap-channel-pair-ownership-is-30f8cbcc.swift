import DocKit

/// DocKit conversion of `IP-102` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-102 — Early-service bootstrap channel-pair ownership is transactional to the kernel-held end granularity.", path: "tarwin/decisions/ip/ip-102-early-service-bootstrap-channel-pair-ownership-is-30f8cbcc")
enum DecisionIP102EarlyServiceBootstrapChannelPairOwnership30F8CBCC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Early-service bootstrap channel-pair ownership is transactional to the kernel-held end granularity. Failure to install the child end closes both ends of the unpublished pair; resolution failure closes the peer end after nothing is written; a startup-write refusal first restores every endpoint the resolution consumed into discovery, then closes the peer end; and registration failure closes the peer end even though the write published into it, because no consumer was ever wired for that end. The child end is never closed after installation: ending the never-started process owns whatever it holds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IP-097 fixed the publication order but not the complete ownership rollback of each failure edge. A bootstrap pair is not yet user-visible, so closing both ends after installation failure cannot race user code; after installation the child belongs to the process even when the process never starts. Restoring consumed endpoints after a pre-publication write refusal is required because those endpoints moved nothing into the message and must remain available to later early services rather than disappearing with the failed boot step. Tests: `EarlyBootTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 92, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
