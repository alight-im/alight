import DocKit

/// DocKit conversion of `PD-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-068 — The Sensors ring record (SampleRing.swift) is eight words in a ring record: timestamp…", path: "tarwin/decisions/pd/pd-068-the-sensors-ring-record-samplering-swift-is-eight-6a5f2c9e")
enum DecisionPD068TheSensorsRingRecordSampleringSwift6A5F2C9E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `Sensors` ring record (`SampleRing.swift`) is eight words in a ring record: timestamp ns (2 words), per-hub sequence, a packed word (hub index 12 bits, sensor index 8, kind 5, value count 3, loss flag), four IEEE single values. A full ring drops the newest sample and flags the next delivered one; `SensorSample.init?` refuses unknown kinds, wrong counts, non-finite values and non-zero reserved bits. A hub serves at most 64 sensors. Same loss policy as the Input ring (the interrupt path never blocks on the service); every field checked because the two ends are different trust domains.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 13.3 item 2 says samples travel a ring and gives no record layout.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2564, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
