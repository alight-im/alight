import DocKit

/// DocKit conversion of `PW-052` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-052 — DeviceSleepDriver measures the device phase of each transition on the Boot clock: from…", path: "tarwin/decisions/pw/pw-052-devicesleepdriver-measures-the-device-phase-of-each-c26fe129")
enum DecisionPW052DevicesleepdriverMeasuresTheDevicePhaseOfC26FE129 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceSleepDriver` measures the device phase of each transition on the Boot clock: from the first suspend request to the last device's answer, and from the first resume request to the last device running, each as the latest and the longest value (`DeviceSleepTimes`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md section 16.3 bounds both at 300 ms on reference devices; without a measurement at the place the requests are made the bound cannot be checked there.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1836, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
