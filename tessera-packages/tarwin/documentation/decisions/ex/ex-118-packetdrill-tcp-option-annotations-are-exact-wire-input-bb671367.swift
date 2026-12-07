import DocKit

/// DocKit conversion of `EX-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-118 — Packetdrill TCP option annotations are exact wire input and scoped semantic output…", path: "tarwin/decisions/ex/ex-118-packetdrill-tcp-option-annotations-are-exact-wire-input-bb671367")
enum DecisionEX118PacketdrillTcpOptionAnnotationsAreExactBB671367 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Packetdrill TCP option annotations are exact wire input and scoped semantic output assertions, not ignored decoration. The harness tokenizes angle-bracket annotations as one field, encodes inbound `mss`, `sackOK`, `wscale`, `nop` and `eol` bytes in script order with TCP header alignment validation, treats `<...>` as packetdrill wildcard, compares outbound MSS/SACK-permitted/window-scale semantics when named, and rejects unknown or malformed annotations. The exact `SO_REUSEADDR` setup line is a fixture no-op because the harness has no address-conflict namespace; other socket options remain unsupported. Upstream-shaped scripts must still be adapted where packetdrill assumes a blocking send-copy completion model rather than Tarwin’s asynchronous endpoint operation ownership.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TCP conformance evidence is meaningless if option bits are either silently dropped or over-asserted as unspecified wire noise. Encoding the named inbound options exercises real negotiation — MSS in particular controls segmentation — while semantic output assertions avoid inventing an exact ordering meaning for nop padding that the TCP wire format does not have. The narrow reuse-address exception is honest because no conflicting endpoint exists in the fixture; broader socket-option ignoring would conceal the behavior under test.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 908, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
