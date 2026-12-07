import DocKit

/// DocKit conversion of `NET-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-046 — The MPTCP option codecs (Mptcp.swift) write through a PacketWriter and read a…", path: "tarwin/decisions/net/net-046-the-mptcp-option-codecs-mptcp-swift-write-through-cfa5a282")
enum DecisionNET046TheMptcpOptionCodecsMptcpSwiftCFA5A282 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The MPTCP option codecs (`Mptcp.swift`) write through a `PacketWriter` and read a `PacketBytes` view; the HMAC an option carries is an inline value (`MpTruncatedMac`: the leftmost 64 or 160 bits for MP_JOIN, the rightmost 64 for ADD_ADDR), an advertised address is a `NetAddress`, and REMOVE_ADDR holds at most 37 identifiers inline. Token, IDSN and the HMACs are computed with the module's own SHA-256 rather than an injected hash. The array forms the unconverted MPTCP session code still calls live in `LegacyArrayForms.swift`; their constructors return nil for an HMAC over 20 octets, an address that is neither IPv4 nor IPv6, or more identifiers than one option holds.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Kernel-profile conversion (NET-036). A TCP option is at most 40 octets, of which REMOVE_ADDR's kind, length and subtype take three, so 37 identifiers is everything the wire can carry and the bound refuses nothing valid. The injected hash was the same function at every call site. `MptcpKernelFormsTests` holds both forms to the same octets and keys.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1949, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
