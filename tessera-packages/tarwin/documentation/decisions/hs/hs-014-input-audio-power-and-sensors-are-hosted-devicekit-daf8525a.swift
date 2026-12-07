import DocKit

/// DocKit conversion of `HS-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-014 — Input, audio, power and sensors are hosted DeviceKit drivers fed by Tessera.app…", path: "tarwin/decisions/hs/hs-014-input-audio-power-and-sensors-are-hosted-devicekit-daf8525a")
enum DecisionHS014InputAudioPowerAndSensorsAreDAF8525A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Input, audio, power and sensors are hosted DeviceKit drivers fed by Tessera.app: `NSEvent` to HID, Core Audio to device streams, IOPowerSources to the power service.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 562, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
