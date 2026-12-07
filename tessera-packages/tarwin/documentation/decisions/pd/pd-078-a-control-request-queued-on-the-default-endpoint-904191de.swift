import DocKit

/// DocKit conversion of `PD-078` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-078 — A control request queued on the default endpoint (XHCIController.submitControl, which…", path: "tarwin/decisions/pd/pd-078-a-control-request-queued-on-the-default-endpoint-904191de")
enum DecisionPD078AControlRequestQueuedOnThe904191DE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A control request queued on the default endpoint (`XHCIController.submitControl`, which is what a `UsbDevice` ring session's control requests are) has the host's time limit, the one a waited-for request has by default (`UsbHostLimits.timeoutMicroseconds`), measured on the controller's microframe counter from when it was queued. `service()` takes back the oldest request whose time has run out by stopping the default endpoint: that request completes `timedOut`, requests queued behind it whose own time has not run out complete `cancelled`, and the endpoint carries the next request. The frame counter's wrap event brings `service()` round at least every two seconds while the controller runs, so no timer is needed; deadlines are kept in queue order and a finished request costs one step over its entry. This replaces the last limitation of PD-077: `UsbSerialDriver` answers such a line request `failed` and goes on, and fails bring-up on a function that never answers. Bulk, interrupt and isochronous transfers keep no limit of the host's: waiting is what they are for, and their owner may cancel them.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 10.2 gives class drivers asynchronous control transfers but an interface-scoped session may not cancel the default endpoint, which it shares with other sessions and the USB core; without a limit one silent device held its class driver's request, and everything queued behind it, for good. USB 2.0 9.2.6.1 bounds a control request at five seconds.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references-1")

        DocMarkdown(#"""
        §5.3, §19; DeviceKit.md 10.2, 16.3; USB 2.0 9.2.6.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2574, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
