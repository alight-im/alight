import DocKit

/// DocKit conversion of `DV-167` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-167 — A PS/2 keyboard input report carries three independent HID control populations in one…", path: "tarwin/decisions/dv/dv-167-a-ps-2-keyboard-input-report-carries-three-34095740")
enum DecisionDV167APs2KeyboardInputReport34095740 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A PS/2 keyboard input report carries three independent HID control populations in one fixed bitmap: Keyboard/Keypad usages for typing and the legacy power, mute and volume keys, System Sleep and Wake, and fifteen Consumer controls for media, browser and application keys behind scan-code-set-2's extended prefix. Every control has its own bit, so extended keys can be held with typing and with one another; repeat make codes produce no new report until state changes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit requires non-HID hardware to be translated to HID, but the extended PS/2 keys are not Keyboard/Keypad usages merely because they arrive on a keyboard. Folding them into the wrong usage page or one shared control would lose independent state and make simultaneous media keys impossible; inventing proprietary events would bypass the HID consumers that already understand System and Consumer pages. Tests: behavioral report decoding of every mapped control and independent held state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 22, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
