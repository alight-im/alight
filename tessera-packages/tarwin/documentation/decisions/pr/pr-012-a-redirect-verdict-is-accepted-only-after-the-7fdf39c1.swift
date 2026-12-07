import DocKit

/// DocKit conversion of `PR-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-012 — A redirect verdict is accepted only after the network composition confirms that its…", path: "tarwin/decisions/pr/pr-012-a-redirect-verdict-is-accepted-only-after-the-7fdf39c1")
enum DecisionPR012ARedirectVerdictIsAcceptedOnly7FDF39C1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A redirect verdict is accepted only after the network composition confirms that its nonzero identifier resolves to an endpoint object. The resolver is a dispatcher callback outside the probe entry; omitting it fails every redirect closed while pass, drop and mark remain unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.3 defines redirect as redirecting to an endpoint, not returning an arbitrary integer. Probe shape validation cannot prove endpoint lifetime or identity, so accepting the integer alone would let a filter redirect traffic to a non-object or reused endpoint slot. Keeping resolution outside the metered probe preserves the verifier boundary and makes unintegrated compositions fail closed rather than silently forwarding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 343, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
