import DocKit

/// DocKit conversion of `PD-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-079 — The Audio family (DeviceKit.md 13.1) is defined in drivers/usb-audio as the target…", path: "tarwin/decisions/pd/pd-079-the-audio-family-devicekit-md-13-1-is-73486ab6")
enum DecisionPD079TheAudioFamilyDevicekitMd1373486AB6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `Audio` family (DeviceKit.md 13.1) is defined in `drivers/usb-audio` as the target `AudioDevice`, as `Serial` and `Network` were defined beside their first driver (PD-062, PD-073). One endpoint is one direction. Its client holds a stream, an A.4 ring pair of 64-byte records (requests configure, start, stop, close, volume, mute, each answered by one reply with its tag; events for hardware control changes, jack changes and unasked stops), and a sample buffer: a ring of frames with a header of 32-bit words. Samples are little-endian linear PCM (16, 24 in three bytes, 32 bits) or 32-bit float; channel positions use the USB audio spatial order; volume is in 1/256 dB. A record with anything in it that its kind does not define is refused whole.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        13.1 names what the family carries and not its shape; no other package had one. The buffer keeps samples off the stream, as 13.1 item 2 asks ("data moves through DMA ring buffers mapped into the audio service").
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        §19; DeviceKit.md 13.1, A.4
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2575, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
