import DocKit

/// DocKit conversion of `NET-076` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-076 — What a connection says of a segment travels with the segment, and the connection's own…", path: "tarwin/decisions/net/net-076-what-a-connection-says-of-a-segment-travels-ecddc167")
enum DecisionNET076WhatAConnectionSaysOfAECDDC167 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        What a connection says of a segment travels with the segment, and the connection's own file names no collection and no class. A connection's emit closure takes a `TcpEmission`: the bytes written (a view valid for the call), the payload size a segmentation train is to be cut to (zero when the segment is not a train), the `TcpReference` whose bytes follow as payload, and whether the checksum field is the partial sum the publisher completes over that payload. A control segment carries none of these. Fast Open data the peer did not acknowledge with the SYN stays in the SYN's flight: the accepted prefix is trimmed from it in place and the flight is restated as data, so nothing is copied out and back. `adoptReferences` gives its reader the room to fill (`(offset, room) -> Bool`) and the reader writes the withdrawn source's bytes straight into the ring that referred to them; the multipath Fast Open mapping reads its payload in place (`withFastOpenMappingPayload`) and the accepted prefix is handed to a copier (`takeFastOpenPrefix(_:)`). `MpPipe.service` and `fastclose` pass the same emission through. The array forms of all of these are in `LegacyArrayForms.swift` for hosted callers and tests; `check-kernel-profile.sh` holds `TcpConnection.swift` to naming no collection or class, though it still reaches storage through growing wrappers and is not yet compiled without allocation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The facts were a class instance the connection wrote and the pump read after the closure ran, because the closure cannot read a connection that is being mutated; a class cannot exist in the kernel profile (NET-036), and a side channel holds the facts of whichever segment last wrote them, so a reader has to know they belong to the segment it was just handed. Carrying the facts in the call makes them exactly those of the segment handed over. Copying unaccepted Fast Open data into an array and back cost an allocation per open and twice the bytes; the flight already holds them. A reader that returns an array allocates per range adopted; filling the ring's room costs the bytes once (measured: the same cost per byte for 200 KB and 4 MB held).
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives")

        DocMarkdown(#"""
        Keeping the class and reading it after the call (not expressible in the profile). Separate closures for plain and referenced segments (two paths through every send site for one fact). Returning the facts from the emit closure's caller (the closure runs inside the mutation that knows them). Dropping the SYN's flight and writing the unaccepted bytes again (loses the retransmission state and copies).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1979, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
