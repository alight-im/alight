import DocKit

/// DocKit conversion of `EX-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-091 — A passive connection created by a valid Fast Open cookie may write response data while still SYN-RECEIVED.", path: "tarwin/decisions/ex/ex-091-a-passive-connection-created-by-a-valid-fast-824ecdef")
enum DecisionEX091APassiveConnectionCreatedByA824ECDEF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A passive connection created by a valid Fast Open cookie may write response data while still SYN-RECEIVED. Its final ACK may acknowledge any cumulative point from the SYN through the end of that early response sequence space. Promotion preserves the original SYN/ACK and response flights so ordinary established cumulative-ACK processing settles or trims exactly the acknowledged range; endpoint sends treat only this cookie-validated SYN-RECEIVED case as writable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        RFC 7413 permits a server to send response data before handshake completion after validating the cookie and does not require the final ACK to cover data the client has not received. Preserving the original flights prevents promotion from falsely treating unacknowledged response bytes as settled, while the ACK-range check keeps simultaneous-open SYN-RECEIVED and arbitrary ACK values outside the Fast Open exception.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 783, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
