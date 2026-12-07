import DocKit

/// DocKit conversion of `NET-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-039 — The receive half of a stream is TcpReassembly: an inline value (base sequence, ring…", path: "tarwin/decisions/net/net-039-the-receive-half-of-a-stream-is-tcpreassembly-0e9ace03")
enum DecisionNET039TheReceiveHalfOfAStream0E9ACE03 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The receive half of a stream is `TcpReassembly`: an inline value (base sequence, ring head, in-order length, FIN offset, withheld window) over two buffers the owner passes on every call, a ring of `capacity` bytes and `maxGaps` words, one per out-of-order run (first offset << 32 | end offset, relative to the first unread byte, most recently changed first). A segment is copied into the ring in at most two block copies per uncovered piece; readers are shown the ring itself as `PacketBytes`, in at most two pieces. `TcpReceiveAck` holds its four SACK blocks inline and writes the option through `PacketWriter`. `TcpReceiveWindow` (the owning form, ring and runs in arrays, readers shown slices of the ring array) is in `LegacyArrayForms.swift` until the connection converts.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        NET-037's rule for state the owner holds by value: no pointer in the value, storage handed in per call, so the connection that embeds it stays movable. Ring and runs are separate buffers because reading needs the ring only for reading while it rewrites the runs, which lets the owning form show a reader the ring array itself rather than a copy. The run budget is at most 32, so the linear passes over the runs are bounded by a constant; nothing depends on the ring's size.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        21.1, 8.2
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1942, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        A literal bitwise vertical bar in the decision cell is preserved as decision text; it is not an additional table column.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
