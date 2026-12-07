import DocKit

/// DocKit conversion of `NET-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-064 — A TCP connection's path and the writer of its segments are TcpPath…", path: "tarwin/decisions/net/net-064-a-tcp-connection-s-path-and-the-writer-0eaf91df")
enum DecisionNET064ATcpConnectionSPathAnd0EAF91DF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A TCP connection's path and the writer of its segments are `TcpPath` (`tarwin-net/Sources/TarwinNet/TcpPath.swift`, compiled by `check-kernel-profile.sh`): the two ends are inline `NetAddress` values, and `writeSegment` writes the IP header, the TCP header, the options padded to a word and the payload at the cursor of a `PacketWriter` over storage the caller supplies, then stores the checksum: complete, or the folded pseudo-header sum when the interface or segmentation offload finishes it, or the uncomplemented partial sum when referenced payload follows in the same packet. It refuses, writing nothing, options beyond 40 bytes, a packet beyond the IP length field and storage too small. `writeTcpTimestamp` and `writeTcpSynOptions` write the options of a segment the same way. The ECN codepoint of a packet is a parameter of `writeIpHeader` rather than a byte patched after the header is built. The listener's peer key is built from the path's `NetAddress` values. The array-returning `encode`, `tcpTimestamp`, `tcpSynOptions` and the array-address initializer remain in `LegacyArrayForms.swift` as wrappers over these until the connection is converted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 21 puts TCP in the kernel, and the kernel profile (AC-008, NET-036) allows no allocation: every segment the connection sent was a fresh array built from two address arrays. Writing at a cursor lets the owner place a segment directly in an interface's transmit storage. The old writer stored the pseudo-header seed after a single fold, which loses a carry when that fold reaches 0x10000; the seed is now fully folded.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Converting the whole connection in one request (3,400 lines with multipath tables, event queues and closures over arrays; carved by leaf as NET-062 and NET-063 did). Keeping `encode` and returning an inline fixed-size buffer (a 64 KB value copied per segment). Patching the traffic class after the header is written (a second pass over bytes the header writer already owns).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1967, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
