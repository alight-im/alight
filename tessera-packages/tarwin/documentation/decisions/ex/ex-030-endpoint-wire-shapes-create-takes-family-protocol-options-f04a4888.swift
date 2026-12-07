import DocKit

/// DocKit conversion of `EX-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-030 — Endpoint wire shapes: create takes (family, protocol, options) in separate words; bind…", path: "tarwin/decisions/ex/ex-030-endpoint-wire-shapes-create-takes-family-protocol-options-f04a4888")
enum DecisionEX030EndpointWireShapesCreateTakesFamilyF04A4888 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Endpoint wire shapes: create takes (family, protocol, options) in separate words; bind (endpoint, address pointer); listen (endpoint, backlog); shutdown (endpoint, how); accept/connect (endpoint, peer or address pointer, port, key); send/receive (endpoint, scatter pointer, count, flags, port, key); sendTo/receiveFrom insert the address pointer as word 3; sendMany/receiveMany share the send/receive shape with 56-byte datagram entries; setOption/getOption (endpoint, option, value pointer, value length). Rights: receive family needs Read, send family and connect need Write, bind/listen/shutdown need Write as state mutation, accept needs Read, setOption needs Manage (configure), getOption needs Inspect. Scatter and datagram arrays share the 1024-entry cap. Addresses and option values travel by pointer because 32-byte structs do not fit the word-passing convention.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the socket semantics, option list and completion encoding but not wire shapes or the rights each operation needs; the mapping follows the generic rights definitions in §3.3 (Read = receive/observe, Write = send/mutate, Manage = configure).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 712, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
