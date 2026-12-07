import DocKit

/// DocKit conversion of `NET-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-062 — A stream's untransmitted payload is TcpOutputRing…", path: "tarwin/decisions/net/net-062-a-stream-s-untransmitted-payload-is-tcpoutputring-tarwin-4cc163fb")
enum DecisionNET062AStreamSUntransmittedPayloadIs4CC163FB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A stream's untransmitted payload is `TcpOutputRing` (`tarwin-net/Sources/TarwinNet/TcpOutput.swift`, compiled by `check-kernel-profile.sh`): owned bytes in a byte ring and ranges of pinned sources (section 21.2) in a ring of four-word records (stream position, source, offset, count), both in storage the owner supplies, with the stream positions ever appended and removed in the header. `append` of bytes that do not fit, or of a range when no record is free, answers false and changes nothing; the owner (the connection's send buffer limit) sizes the storage. `headBytes` hands out the head run as at most two pieces of the ring. `adopt(source, read:)` replaces the queued ranges of one source with owned copies in place: it refuses before reading when the copies do not fit, opens a gap at each range by sliding the owned runs upward from the newest (each byte moves once), has `read` fill each gap (in two calls where a gap crosses the end of the ring), and on a failed read slides the runs back, leaving the queue as it was; ranges of other sources keep their order. `TcpReference` moved to this file. `TcpOutputQueue` (`LegacyArrayForms.swift`) owns and doubles the storage for the unconverted connection, gives bytes back when a quarter or less is in use, and reads the ring without copying its storage.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        AC-008 and NET-036: the previous form was two `ArraySlice`s compacted by reallocation, and `adopt` built a merged array. The connection is the next file to convert and holds this queue; converting the queue first lets the connection take storage for it from its owner. Adoption has to be exact because the sequence space of the ranges is already committed: a queue left half-adopted after a failed read would send bytes from memory the sender withdrew.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keeping owned bytes as separate chunks beside the ranges so adoption never moves bytes: a segment would then span chunks and every emission would need a gather. Refusing adoption unless the ring has scratch space for a second copy: doubles the worst-case memory of a send buffer for a rare operation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1965, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
