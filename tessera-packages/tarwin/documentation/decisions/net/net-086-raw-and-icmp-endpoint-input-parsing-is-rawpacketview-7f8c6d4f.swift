import DocKit

/// DocKit conversion of `NET-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-086 — Raw and ICMP endpoint input parsing is RawPacketView…", path: "tarwin/decisions/net/net-086-raw-and-icmp-endpoint-input-parsing-is-rawpacketview-7f8c6d4f")
enum DecisionNET086RawAndIcmpEndpointInputParsing7F8C6D4F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Raw and ICMP endpoint input parsing is `RawPacketView` (`tarwin-net/Sources/TarwinNet/RawInput.swift`, compiled by `check-kernel-profile.sh`): family, transport-payload bounds, upper-layer protocol and inline source and destination addresses read in place from one `PacketBytes`. IPv4 uses the shared validated header parser and IPv6 uses the shared extension-chain parser, so link padding, Hop-by-Hop or Destination Options bytes and fragments before reassembly are never reinterpreted as transport payload. `payload(in:)` returns a checked view rather than copying. The array-spelling `ipPayloadView` moves to `LegacyArrayForms.swift` for unconverted callers; `NetPump`'s raw tap uses the view form directly and converts back only where its mailbox and index objects still spell addresses as arrays. `tests/TarwinNetTests/RawInput.swift` checks IPv4 padding exclusion, IPv6 extension-chain payload position, the hosted array spelling and that parse cost does not grow with payload size.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.1 requires raw IP input as part of the kernel stack, and the kernel profile (AC-008, NET-036) allows no array. The parser copied both addresses into arrays for every packet even before any endpoint copy was admitted, and checksum validation copied the payload again merely to read it. Inline addresses and a checked payload view make parsing independent of payload size and keep wire memory borrowed only for the synchronous demux.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keep the array parser (not expressible in the profile and two allocations per packet). Parse only the base IPv6 header (padding-only extension bytes would be misreported as protocol and payload). Copy the payload once for every candidate before policy or checksum admission (copy-tap semantics require a copy only for an admitted endpoint). Expose mutable access (the parser has no ownership of the packet and mutation would violate the input chain's borrow discipline).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1988, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
