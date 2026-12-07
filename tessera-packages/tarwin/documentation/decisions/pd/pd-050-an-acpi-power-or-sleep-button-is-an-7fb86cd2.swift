import DocKit

/// DocKit conversion of `PD-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-050 — An ACPI power or sleep button is an Input family device with a one-byte HID report of…", path: "tarwin/decisions/pd/pd-050-an-acpi-power-or-sleep-button-is-an-7fb86cd2")
enum DecisionPD050AnAcpiPowerOrSleepButton7FB86CD2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An ACPI power or sleep button is an `Input` family device with a one-byte HID report of Generic Desktop System Control usages: System Power Down (0x81), System Sleep (0x82) and System Wake Up (0x83). `Notify` 0x80 delivers the button's usage pressed and then released, with one timestamp; `Notify` 0x02 delivers System Wake Up the same way. A button notified while its driver is suspended delivers System Wake Up after resume and not its own usage. The fixed-feature power button of the FADT is not a device node and is not driven here.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.3 and DeviceKit.md 14 route keys through the input service, and HID already defines these three keys, so the policy for the power button sits with the policy for every other key and needs no new family. Firmware reports a press, never a release or a hold, so the pair is the only truthful report. ACPI 6.4 4.8.2.2.1.2 says a press that wakes the system is a wake and must not be acted on as a request to power down.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2501, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
