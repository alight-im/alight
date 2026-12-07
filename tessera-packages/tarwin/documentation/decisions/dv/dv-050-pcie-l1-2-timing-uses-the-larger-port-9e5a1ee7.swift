import DocKit

/// DocKit conversion of `DV-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-050 — PCIe L1.2 timing uses the larger port Common_Mode_Restore_Time and the larger actual…", path: "tarwin/decisions/dv/dv-050-pcie-l1-2-timing-uses-the-larger-port-9e5a1ee7")
enum DecisionDV050PcieL12TimingUsesThe9E5A1EE7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PCIe L1.2 timing uses the larger port Common_Mode_Restore_Time and the larger actual T_POWER_ON time of the link partners; equal T_POWER_ON times deterministically use the downstream port encoding. T_POWER_ON scale 3 is reserved and rejects the capability sample. LTR_L1.2_THRESHOLD is bounded T_POWER_OFF (2 µs) plus minimum T_L1.2 (4 µs), common-mode restore and T_POWER_ON, rounded upward into the architected LTR scale/value encoding. Timing fields are computed separately from enable bits because L1.2 must be disabled while timing is programmed, and substate enables must be cleared child-first then set parent-first.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.1 requires L1 substates under manager power policy but does not define the timing calculation or mutation order. PCIe makes these fields link properties rather than independent endpoint preferences, so maxima are the only values safe for both ports. Upward rounding is required because entering L1.2 with a smaller tolerance than the transition cost violates the latency contract; separating timing from enable bits preserves the architected child/parent ordering instead of embedding policy in one opaque dword.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1158, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
