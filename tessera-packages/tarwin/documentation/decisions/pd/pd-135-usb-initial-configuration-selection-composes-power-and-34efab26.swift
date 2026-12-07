import DocKit

/// DocKit conversion of `PD-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-135 — USB initial configuration selection composes power and periodic-bandwidth admission in…", path: "tarwin/decisions/pd/pd-135-usb-initial-configuration-selection-composes-power-and-34efab26")
enum DecisionPD135UsbInitialConfigurationSelectionComposesPower34EFAB26 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        USB initial configuration selection composes power and periodic-bandwidth admission in one deterministic order: configurations are tried by ascending `bConfigurationValue` among those whose power fits, each candidate's default endpoints are offered to the xHCI Configure Endpoint command before `SET_CONFIGURATION`, and only the command's Bandwidth Error moves selection to the next candidate. Every other controller or device failure remains terminal. Driver-visible endpoint and ring state is committed only after the command succeeds, so a bandwidth refusal leaves nothing to undo.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 makes the xHCI driver responsible for configuration selection together with bandwidth and power budgeting, while DV-071 fixed only the power half of the ordering. The controller's admission is authoritative because periodic cost depends on speed, interval, burst/companion evidence and everything already sharing the root-port or transaction-translator budget. Falling back only on the exact bandwidth completion keeps malformed evidence and hardware faults fail-closed while making the order deterministic. Test: `SimulationTests.testEnumerationChoosesTheNextConfigurationWhenBandwidthWillNotAdmitTheFirst`. No separate benchmark is meaningful: USB bounds configurations by one byte and endpoint contexts by the xHCI slot format, and selection never scans devices or transfer history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3055, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
