import DocKit

/// DocKit conversion of `VM-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-010 — tvmm virtio-pmem uses the non-shared-memory-region form: feature bit zero is not…", path: "tarwin/decisions/vm/vm-010-tvmm-virtio-pmem-uses-the-non-shared-memory-ad67210b")
enum DecisionVM010TvmmVirtioPmemUsesTheNonAD67210B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm virtio-pmem uses the non-shared-memory-region form: feature bit zero is not offered, so the immutable configuration supplies the absolute page-aligned guest-physical start and size. The backing is VM-scoped, exclusive to the device and may not alias ordinary RAM. Flush requests are exactly one four-byte driver-readable command followed by at least four device-writable bytes; unknown types complete as -1 without starting a backing flush, while malformed chains break the queue before host effects. A type-zero flush owns one asynchronous host operation at a time. Backpressure or an in-progress flush leaves the descriptor head unconsumed and is retried by the device-loop continuation; completion consumes that operation exactly once and writes little-endian 0 or -1 only after the host proves prior writes durable across reset and power failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Virtio 1.3 §5.19 requires persistent-memory flush completion ordering and defines only one request type, but does not choose queue backpressure, unknown-type handling or the host ownership boundary. Dropping a posted flush would violate the driver's durability ordering, while a synchronous fabrication would falsely claim persistence. The single-operation state machine preserves exact ownership without blocking other queues; failing unknown types without host effects avoids imposing write ordering work the request never named. Tarwin memory-object composition requires page alignment, and exclusive backing follows the virtio security countermeasure rather than sharing a cache side channel between devices.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1208, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
