import DocKit

/// DocKit conversion of `PD-080` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-080 — The sample buffer's header holds, written by the driver under a sequence word that is…", path: "tarwin/decisions/pd/pd-080-the-sample-buffer-s-header-holds-written-by-763b8486")
enum DecisionPD080TheSampleBufferSHeaderHolds763B8486 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The sample buffer's header holds, written by the driver under a sequence word that is odd while it writes: the position (frames the hardware has played or captured since start), the monotonic time of that position, `taken` (playback frames copied out of the ring) and the count of silent frames sent in place of frames the client had not written. The client writes one number, the frames it has put in the ring. Frame `n` is at ring index `n % frames`. The driver takes `min(written - taken, ring)` frames clamped at zero, so nothing the client writes there moves it outside the ring; a playback underrun sends silence, counts it and does not advance `taken`, so late frames are played late, not dropped. Start sets the position to zero and the client counts from zero again. A ring holds at least two periods and what the driver keeps on the bus.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        13.1 item 2 requires the hardware position with monotonic timestamps at least once a period "so the audio service computes latency and drift exactly": with position, `taken` and the silence count the frames queued in the device are `taken + silent - position` exactly. Each side treats the other's words as hostile (§19).
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        §19; DeviceKit.md 13.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2576, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
