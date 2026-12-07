import DocKit

/// DocKit conversion of `NET-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-006 — IPv4 receive validates option TLV framing before transport demux.", path: "tarwin/decisions/net/net-006-ipv4-receive-validates-option-tlv-framing-before-transport-4269d551")
enum DecisionNET006Ipv4ReceiveValidatesOptionTlvFraming4269D551 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        IPv4 receive validates option TLV framing before transport demux. NOP and END are interpreted; delivery-independent and unrecognized self-delimiting options are skipped. Loose/strict source routes are accepted only when their pointer shows the route complete at this destination; an incomplete source route is unsupported rather than forwarded or delivered as an ordinary direct packet, and multiple source-route options are malformed. Fragmented packets carrying options are reassembled only from the first fragment's complete option chain: selectively copied non-first fragments may have a smaller IHL, their option bytes never contribute to the delivered header, and the first header tightens the provisional payload bound once it arrives.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21.1 requires IPv4 but does not define its option profile. RFC 1122 requires robust host option framing and final-destination source-route handling, while RFC 791 fragmentation copies options per copied flag, so a fragment's own IHL is not the original IHL. Tarwin's host kernel has no forwarding path. This accepts the options that cannot change local delivery semantics, refuses the forwarding case fail-closed, and keeps fragment reassembly honest rather than treating copied non-first option bytes as equivalent to the first fragment's authoritative option chain.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 572, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
