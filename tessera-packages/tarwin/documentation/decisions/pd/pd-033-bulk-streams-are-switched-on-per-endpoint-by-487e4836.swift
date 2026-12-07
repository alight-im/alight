import DocKit

/// DocKit conversion of `PD-033` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-033 — Bulk streams are switched on per endpoint by the class driver (enableStreams, ring…", path: "tarwin/decisions/pd/pd-033-bulk-streams-are-switched-on-per-endpoint-by-487e4836")
enum DecisionPD033BulkStreamsAreSwitchedOnPer487E4836 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Bulk streams are switched on per endpoint by the class driver (`enableStreams`, ring operation 10), never by the USB core, and off again by `disableStreams` (operation 11), by `setInterface` away from the endpoint, and when the ring session that asked for them closes. The endpoint gets `count` streams or as many fewer as the device's companion descriptor, the controller's MaxPSASize and the host's limit of 255 allow; the stream context array is linear (LSA), sized to the next power of two above the count, and every stream has a one-page transfer ring allocated at the switch. The switch is one Configure Endpoint that drops and adds the endpoint, so what was queued on it is cancelled first. On a stream endpoint a transfer must name a stream from 1 to the count; on any other the stream must be zero. `cancel`, a halt's recovery and a suspend act on the whole endpoint: every queued transfer on every stream completes cancelled and Set TR Dequeue Pointer is issued for each stream a transfer was left on.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md §10.2 gives class drivers the `UsbDevice` family and its endpoint descriptions carry the stream count, but neither says who asks for streams or how many. Only the class driver knows whether its protocol uses them (a bulk-only storage driver must find a plain endpoint). 255 streams fill one page of stream contexts, which needs no secondary arrays and covers USB Attached SCSI's queue depths; eager rings keep a transfer's cost independent of whether its stream was used before. A controller stops and resets endpoints, not streams, so endpoint-wide cancellation is the only kind that leaves no transfer in an unknown state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2348, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
