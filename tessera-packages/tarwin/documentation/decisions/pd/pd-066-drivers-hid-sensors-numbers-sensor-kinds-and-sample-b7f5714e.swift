import DocKit

/// DocKit conversion of `PD-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-066 — drivers/hid-sensors numbers sensor kinds and sample formats as LibTessera 16.2 does…", path: "tarwin/decisions/pd/pd-066-drivers-hid-sensors-numbers-sensor-kinds-and-sample-b7f5714e")
enum DecisionPD066DriversHidSensorsNumbersSensorKindsB7F5714E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `drivers/hid-sensors` numbers sensor kinds and sample formats as LibTessera 16.2 does (`SensorKind`, `SensorSampleFormat`). LibTessera gives no units; samples are single-precision values in m/s² (accelerometer, gravity), rad/s (gyroscope), µT (magnetometer), hPa (barometer), lux, cm (proximity), °C, percent, and a unit quaternion x, y, z, w (rotation vector). A presence-only proximity sensor reports 0 when something is near and 1 (its declared maximum) otherwise. One numbering from driver to application; SI-derived units the service can pass through. Changing a unit changes `Layout.swift`'s `Quantity.factor` only.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 13.3 names the kinds and says samples are timestamped; neither it nor LibTessera 16.2 fixes units or a driver-side numbering.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2562, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
