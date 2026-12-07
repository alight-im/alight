import DocKit

/// DocKit conversion of `PD-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-070 — A sensor with its own time stamp field has its samples placed at device time plus an…", path: "tarwin/decisions/pd/pd-070-a-sensor-with-its-own-time-stamp-field-430d7824")
enum DecisionPD070ASensorWithItsOwnTime430D7824 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A sensor with its own time stamp field has its samples placed at device time plus an offset to the system clock. The offset is set at a sample that cannot be placed with the current one: the first, one that would be later than its report's arrival, or one older than the sensor's report latency plus one second; that sample gets its arrival time. Time stamps of one sensor never decrease. The first batch after enabling therefore carries arrival times. A batch's samples keep their spacing without trusting the device's clock beyond one batching window; no sample is from the future.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 13.3 item 2: timestamped samples, with batching; the spec does not say whose clock.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2566, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
