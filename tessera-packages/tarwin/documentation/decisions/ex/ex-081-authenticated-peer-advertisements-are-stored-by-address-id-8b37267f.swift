import DocKit

/// DocKit conversion of `EX-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-081 — Authenticated peer advertisements are stored by address ID alongside, but separately…", path: "tarwin/decisions/ex/ex-081-authenticated-peer-advertisements-are-stored-by-address-id-8b37267f")
enum DecisionEX081AuthenticatedPeerAdvertisementsAreStoredBy8B37267F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Authenticated peer advertisements are stored by address ID alongside, but separately from, observed subflow source addresses. An omitted port resolves to the sending subflow's peer port; an ID cannot advertise a different address until removed. REMOVE_ADDR ignores unknown IDs, withdraws known addresses and sends up to three TCP probes on their subflows, retrying publication and stopping on valid peer activity. Future joins to withdrawn addresses are refused unless a live ID confirms that exact address and port; even a join minted before removal is checked before its SYN.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 sections 3.2 and 3.4 require address-ID correlation across NAT, allow multiple ports for an address, and require checking path liveness before closing a removed path. Observed addresses may differ from the advertised address, so comparing them would reject valid NAT traffic. One lost probe response does not establish that a path is dead, so partial or invalid probing never triggers its closure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 773, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
