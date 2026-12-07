import DocKit

/// DocKit conversion of `DV-029` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-029 — PCIe-tunnel device identity is the opaque exact byte key (router identity…", path: "tarwin/decisions/dv/dv-029-pcie-tunnel-device-identity-is-the-opaque-exact-1c52432b")
enum DecisionDV029PcieTunnelDeviceIdentityIsThe1C52432B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PCIe-tunnel device identity is the opaque exact byte key (router identity, vendor/device IDs and serial where present) of the shell's persistent seen-device record, bounded at 256 nonzero bytes. A device without a usable identity is refused outright rather than approved, because one approval would otherwise cover every unidentifiable device. A locked system never reaches the approval prompt — the tunnel waits in the DK-0060 condition — and only an approval given while unlocked joins the persistent record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2.3 requires user approval "while the system is unlocked" for devices "the system has not seen" without defining device identity, the seen-record key, or locked-system behavior. Exact-byte identity is the narrowest keying that cannot confuse devices; refusing identity-less devices is forced because approval is per-device and meaningless without a per-device key, and excluding locked-session answers from the record is the plain reading of approval being tied to the unlocked session.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1137, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
