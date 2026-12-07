import DocKit

/// DocKit conversion of `HS-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-012 — Networking: Tarwin endpoints are backed by BSD sockets opened by tarwind, one per endpoint.", path: "tarwin/decisions/hs/hs-012-networking-tarwin-endpoints-are-backed-by-bsd-sockets-e1dea77e")
enum DecisionHS012NetworkingTarwinEndpointsAreBackedByE1DEA77E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Networking: Tarwin endpoints are backed by BSD sockets opened by `tarwind`, one per endpoint. Packet filtering and per-app rules run in `tarwind` before the socket call. No vmnet.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 560, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
