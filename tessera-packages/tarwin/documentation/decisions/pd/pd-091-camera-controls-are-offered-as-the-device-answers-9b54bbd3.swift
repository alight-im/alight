import DocKit

/// DocKit conversion of `PD-091` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-091 — Camera controls are offered as the device answers for them: one listed in a unit's…", path: "tarwin/decisions/pd/pd-091-camera-controls-are-offered-as-the-device-answers-9b54bbd3")
enum DecisionPD091CameraControlsAreOfferedAsThe9B54BBD3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Camera controls are offered as the device answers for them: one listed in a unit's `bmControls` whose GET_INFO, range or current value cannot be read is not offered; one without the SET capability is offered as not settable. A value asked for is clamped to the range and brought down to the step before it is sent, and the reply carries the value in effect. A SET_CUR the device stalls (a manual value while its automatic mode holds the control) is answered `invalid` with the value unchanged. `exposureAutomatic` is 1 for the automatic and aperture-priority modes of the auto-exposure mode control and 0 for manual and shutter-priority, set as aperture priority where the device has it and automatic otherwise, and as manual where it has it and shutter priority otherwise; the privacy shutter is only reported.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2587, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
