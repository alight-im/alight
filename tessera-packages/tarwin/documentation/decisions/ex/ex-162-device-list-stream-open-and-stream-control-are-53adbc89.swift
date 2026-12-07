import DocKit

/// DocKit conversion of `EX-162` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-162 — Device.list, Stream.open and Stream.control are the Devices service's: the context…", path: "tarwin/decisions/ex/ex-162-device-list-stream-open-and-stream-control-are-53adbc89")
enum DecisionEX162DeviceListStreamOpenAndStream53ADBC89 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Device.list`, `Stream.open` and `Stream.control` are the Devices service's: the context proves the port (Write) and, for `Stream.control`, the client end (Write), and passes the call to `StreamCallMachine.forwardStream` with their koids. `StreamOutcome` gains `peerClosed` (27), `outOfMemory` (30) and `tooManyHandles` (33). Stream records are under lock class 25 and the pool's gate under 26; a record's lock is taken inside a process's table lock and outside a port's.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.4 gives enumeration and the class entitlements to the service that brokers the device, and `Stream.control` requests are device-defined. The channel to that service is the composition's, as for the Presence calls (EX-128).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 952, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
