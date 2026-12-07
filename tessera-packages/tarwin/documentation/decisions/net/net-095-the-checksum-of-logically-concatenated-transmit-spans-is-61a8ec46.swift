import DocKit

/// DocKit conversion of `NET-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-095 — The checksum of logically concatenated transmit spans is ConcatenatedChecksum in…", path: "tarwin/decisions/net/net-095-the-checksum-of-logically-concatenated-transmit-spans-is-61a8ec46")
enum DecisionNET095TheChecksumOfLogicallyConcatenatedTransmit61A8EC46 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The checksum of logically concatenated transmit spans is `ConcatenatedChecksum` in `tarwin-net/Sources/TarwinNet/NetBytes.swift`: a stateful Internet-checksum accumulator fed `PacketBytes` views in wire order, carrying the odd high byte across empty and nonempty span boundaries and folding it only at the end. The hosted contiguous-memory checksum helper is an adapter that copies a span only because its composition has no direct-memory checksum primitive; kernel fast paths feed pinned or ring memory in place. `tests/TarwinNetTests/EndpointZeroCopy.swift` covers odd and empty boundaries and equivalence with summing the whole logical payload once.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires zero-copy UDP sends to validate the checksum over the logical datagram, not over each scatter span independently, while the kernel profile (AC-008, NET-036) allows no temporary concatenating copy. RFC 1071 byte order makes an odd span boundary part of the following word, so the carry is mechanism, not caller policy. Keeping the accumulator in already converted `NetBytes` makes it available wherever `PacketBytes` views are used without a new owner-storage type.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Sum each span independently (misaligns bytes after an odd boundary). Concatenate spans into a temporary buffer before checksumming (an extra copy and allocation the zero-copy path exists to avoid). Expose only the hosted address-and-copy callback form (not expressible without allocation in the kernel profile).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1995, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
