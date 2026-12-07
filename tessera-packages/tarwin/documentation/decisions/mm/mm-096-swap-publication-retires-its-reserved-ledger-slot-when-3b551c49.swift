import DocKit

/// DocKit conversion of `MM-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-096 — Swap publication retires its reserved ledger slot when the backing sink is missing or…", path: "tarwin/decisions/mm/mm-096-swap-publication-retires-its-reserved-ledger-slot-when-3b551c49")
enum DecisionMM096SwapPublicationRetiresItsReservedLedger3B551C49 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swap publication retires its reserved ledger slot when the backing sink is missing or too small, without reusing its nonce. Encryption writes ciphertext directly to the sink rather than copying plaintext there first.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A failed backing acquisition must not exhaust the swap ledger, and the sink may be mapped to persistent storage where staging plaintext violates the encrypted-swap contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 816, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
