import DocKit

/// DocKit conversion of `PW-158` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-158 — DeviceTreeOperatingPoint.performanceLevel preserves the optional one-cell opp-level…", path: "tarwin/decisions/pw/pw-158-devicetreeoperatingpoint-performancelevel-preserves-the-b8848fbf")
enum DecisionPW158DevicetreeoperatingpointPerformancelevelPreservesTheB8848FBF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `DeviceTreeOperatingPoint.performanceLevel` preserves the optional one-cell `opp-level`, and `deviceTreeFrequencyControlPoints` turns a CPU's strictly ascending operating points into `FrequencyControlPoint` entries using exactly that firmware performance level as the control and `clock-latency-ns` as transition latency. Conversion validates every input before writing output and refuses missing levels, unordered or zero frequencies or insufficient storage. Malformed or duplicated `opp-level` properties remain malformed devicetree evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Firmware-controlled frequency hardware is normally requested with a performance level rather than the Hertz value the scheduler understands. Inferring a control from frequency or table order would invent machine behavior, while ignoring `opp-level` leaves real devicetree machines unable to construct an honest `ClusterFrequencyActuator`. Frequency remains scheduler evidence and level remains hardware control; conversion refuses tables that do not provide enough evidence rather than guessing. Tests: `DeviceTreeOperatingPointTests` control conversion, malformed-input and scale cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 64, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
