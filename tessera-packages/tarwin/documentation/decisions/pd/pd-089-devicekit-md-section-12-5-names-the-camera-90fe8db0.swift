import DocKit

/// DocKit conversion of `PD-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-089 — DeviceKit.md section 12.5 names the Camera family and no package holds it; it is…", path: "tarwin/decisions/pd/pd-089-devicekit-md-section-12-5-names-the-camera-90fe8db0")
enum DecisionPD089DevicekitMdSection125Names90FE8DB0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        DeviceKit.md section 12.5 names the `Camera` family and no package holds it; it is defined beside its first driver, in `drivers/usb-video` as target `CameraDevice`, like `Audio` and `Bluetooth` (PD-079, PD-085). A camera is described by its modes (pixel format, size, frame intervals in 100 ns units), its controls with range, step and initial value, and whether it has a button. Its stream is an A.4 ring pair of records (configure, start, stop, close, set a control; replies, control changes, the button, unasked stops) and a frame buffer shared with the client: a round of at least two slots that only the driver writes, each holding one whole frame with its number (from one at each start) and the monotonic time it arrived, read under a per-slot sequence so a client never sees a frame half written. A client that falls behind loses the oldest frames; the driver never waits for it. A buffer that holds fewer than two of the format's frames is refused at configure.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2585, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
