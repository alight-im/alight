import DocKit

/// DocKit conversion of `DV-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-046 — PCIe Advanced Error Reporting separates correctable, nonfatal uncorrectable and fatal…", path: "tarwin/decisions/dv/dv-046-pcie-advanced-error-reporting-separates-correctable-e22ec649")
enum DecisionDV046PcieAdvancedErrorReportingSeparatesCorrectableE22EC649 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PCIe Advanced Error Reporting separates correctable, nonfatal uncorrectable and fatal uncorrectable bits using the effective severity mask. Correctable errors other than Advisory Non-Fatal are delivered without driver recovery because hardware has already corrected them; Advisory Non-Fatal does not add a second recovery decision because its underlying unmasked nonfatal uncorrectable bits are delivered in the same event; nonfatal uncorrectable errors are the recoverable errors that invoke driver recovery; any fatal bit enters transparent restart and subsumes recovery even when nonfatal bits coexist. The driver always receives the exact unmasked bit sets first, masked bits produce no event, and reserved/undefined bits in status, mask or severity reject the whole sample fail-closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.1 says AER errors are delivered, recoverable errors trigger recovery and fatal errors restart, but does not define correctable-error handling, simultaneous-bit precedence or malformed-register policy. PCIe AER already distinguishes correctable from uncorrectable errors, so treating correctable delivery as informational is the narrowest reading; fatal-first ordering is required because restart revokes the device context in which recovery would run. Exact bitsets avoid losing co-signalled errors, while fail-closed reserved-bit validation prevents firmware or composition corruption from being interpreted as a hardware-defined event.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1154, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
