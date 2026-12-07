import DocKit

/// DocKit conversion of `NET-092` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-092 — An interface transmit bridge's outstanding pin identities are TxPinTable…", path: "tarwin/decisions/net/net-092-an-interface-transmit-bridge-s-outstanding-pin-identities-b4ecef75")
enum DecisionNET092AnInterfaceTransmitBridgeSOutstandingB4ECEF75 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An interface transmit bridge's outstanding pin identities are `TxPinTable` (`tarwin-net/Sources/TarwinNet/TxPins.swift`, compiled by `check-kernel-profile.sh`) in words the owner supplies: one keyed index from the bridge-owned queue token to whether the token is copy-pool memory or caller-referenced memory, its pool slot or caller pin, flow, offload request and scatter-vector count, plus a keyed reverse index from caller pin to bridge token. Its capacity is the transmit queue's packet capacity. The release owner or closure of a referenced pin remains composition state outside the table.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Queue tokens and caller pins are different namespaces and may be numerically equal, while a caller pin may be outstanding only once. Exact keyed indexes make dispatch, completion and duplicate-pin validation independent of unrelated queued packets; carrying the offload request for both pin kinds keeps zero-copy Ethernet transmission from silently falling back to software behavior. `TxPinTableTests` covers namespace independence, deletion probe integrity, capacity refusal and access cost at 16 and 4096 pins.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1992, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
