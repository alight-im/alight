import DocKit

/// DocKit conversion of `EX-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "EX-032 — Stream wire shapes: deviceList (class, out pointer, out length, port, key); streamOpen…", path: "tarwin/decisions/ex/ex-032-stream-wire-shapes-devicelist-class-out-pointer-out-bc4387d0")
enum DecisionEX032StreamWireShapesDevicelistClassOutBC4387D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        Stream wire shapes: deviceList (class, out pointer, out length, port, key); streamOpen (descriptor pointer, port, key); streamBuffer (stream, index) synchronous returning the Memory handle; streamEnqueue (stream, index, packet pointer, port, key); start/stop/flush (stream, port, key); reconfigure (stream, descriptor pointer, port, key); control (stream, request, in pointer, in length, out pointer, out length, port, key). Descriptors (96 bytes) and packets (32 bytes) travel by pointer. Rights: start/stop/flush/control need Write as state mutation, reconfigure needs Manage, buffer needs Inspect, enqueue preflights type only because direction decides Read versus Write. Device.list and Stream.open have no stream handle and preflight the port only.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        The spec fixes the stream model, descriptor layouts and completion encoding but not wire shapes or per-call rights; the mapping follows §3.3 generic rights.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 714, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
