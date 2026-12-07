import DocKit

/// DocKit conversion of `PD-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-081 — UsbAudioDriver reports a stream's position when a data transfer completes: the frames…", path: "tarwin/decisions/pd/pd-081-usbaudiodriver-reports-a-stream-s-position-when-a-b82798ff")
enum DecisionPD081UsbaudiodriverReportsAStreamSPositionB82798FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `UsbAudioDriver` reports a stream's position when a data transfer completes: the frames in it are added and the stamp is the completion's controller microframe carried to the monotonic clock by the least difference `now - microframe` seen over the last two windows of 256 completions. A transfer covers `transferMicroseconds` (1 ms by default) and never more than a period, and four are kept on the bus. Playback frames whose service interval the controller missed still advance the position: their time on the bus has passed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 10.2 gives completions stamped from the controller's frame counter and 13.1 wants monotonic stamps; a completion is taken no earlier than it happened, so the least difference is the nearest to the true one, and windows let the two clocks drift apart.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        DeviceKit.md 10.2, 13.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2577, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
