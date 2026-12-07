import DocKit

/// DocKit conversion of `PD-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-075 — Bytes are never dropped by the driver.", path: "tarwin/decisions/pd/pd-075-bytes-are-never-dropped-by-the-driver-received-fcfce9a4")
enum DecisionPD075BytesAreNeverDroppedByTheFCFCE9A4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Bytes are never dropped by the driver. Received bytes stay in their transfer lane, and the lane off the bus, until the client's ring has taken them, so a client that does not read makes the device NAK; requests stay in the client's ring while the device does not take bytes. Only bytes of a transfer the device failed, or held when the function fails or is removed, are counted lost (`bytesLost`). Transfers cancelled by suspend are sent again first after resume. No zero-length packet follows a whole-packet transfer.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        USB bulk pipes carry flow control end to end; dropping in the middle would make a reliable link lossy. A serial stream has no message boundaries, so a zero-length packet marks nothing.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        §19; DeviceKit.md 10.2, 16.4
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2571, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
