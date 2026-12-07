import DocKit

/// DocKit conversion of `EX-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-069 — Ordinary TCP endpoint connects offer MP_CAPABLE and listeners answer a valid offer…", path: "tarwin/decisions/ex/ex-069-ordinary-tcp-endpoint-connects-offer-mp-capable-and-ccd4a77c")
enum DecisionEX069OrdinaryTcpEndpointConnectsOfferMpCCD4A77C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ordinary TCP endpoint connects offer MP_CAPABLE and listeners answer a valid offer, drawing fresh per-connection keys from the worker's injected entropy. An absent or invalid peer option falls back to plain TCP.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 21 requires MPTCP v1, while LibTessera section 15 exposes no multipath-specific protocol or enable flag. Opportunistic negotiation is the accessible socket behavior and RFC 8684 preserves interoperability with TCP-only peers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 761, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
