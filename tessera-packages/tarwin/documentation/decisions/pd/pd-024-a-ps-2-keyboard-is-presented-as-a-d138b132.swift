import DocKit

/// DocKit conversion of `PD-024` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-024 — A PS/2 keyboard is presented as a HID keyboard whose input report has one bit per…", path: "tarwin/decisions/pd/pd-024-a-ps-2-keyboard-is-presented-as-a-d138b132")
enum DecisionPD024APs2KeyboardIsPresentedD138B132 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A PS/2 keyboard is presented as a HID keyboard whose input report has one bit per Keyboard/Keypad usage (0x04 to 0xE7) rather than the boot layout's six key slots, and whose output report is the three lock lights. The driver runs the keyboard in scan code set 2 with the controller's translation off. A repeated make code of a held key produces no report; an overrun byte or a keyboard that announces itself again releases every key. A PS/2 mouse is a HID mouse with five buttons, 16-bit relative X and Y (screen-down positive) and a wheel (away from the user positive); a packet whose counter overflowed reports no movement on that axis. Vendor is 0 and product is the identity the device returned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 13.2 requires translation to HID but not the report shape. A bitmap never loses keys to rollover, and the generic HID driver already reads any descriptor. Untranslated set 2 is what the keyboard natively sends and has no ambiguous codes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2340, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
