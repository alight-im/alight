import DocKit

/// DocKit conversion of `EX-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-084 — Locally initiated REMOVE_ADDR immediately removes affected subflows from new data…", path: "tarwin/decisions/ex/ex-084-locally-initiated-remove-addr-immediately-removes-affected-dc5fb3a2")
enum DecisionEX084LocallyInitiatedRemoveAddrImmediatelyRemovesDC5FB3A2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Locally initiated REMOVE_ADDR immediately removes affected subflows from new data scheduling while preserving their session attachment for the close. An already assigned chunk drains on its original subflow; unassigned and returned tail data remains eligible for surviving subflows. Once no assigned chunk is pending, a live affected subflow closes with an ordinary TCP FIN, retried without state change under egress backpressure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 8684 section 3.4.2 says REMOVE_ADDR terminates subflows using the withdrawn address, while a still-functioning subflow MUST close through the regular TCP FIN exchange rather than RST. Stopping new assignments prevents extending use of the withdrawn address without corrupting mappings already bound to the wire.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 776, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
