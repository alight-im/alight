import DocKit

/// DocKit conversion of `PW-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-049 — The power plane of §26.3 is built from the kernel's device registry (DevicePowerPlane…", path: "tarwin/decisions/pw/pw-049-the-power-plane-of-26-3-is-built-ab262f9f")
enum DecisionPW049ThePowerPlaneOf263AB262F9F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The power plane of §26.3 is built from the kernel's device registry (`DevicePowerPlane`, product `TarwinPowerDevices`): every registered device is a node, a device depends on its parent, and DeviceKit's platform services may supply further dependencies by registry identifier. A plane belongs to one registry revision: it cannot be built while the registry is reconciling a hot-plug, and `isCurrent` says whether it still describes the machine. A supplied dependency on an absent device refuses the plane; a cycle refuses the controller built from it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §26.3 says "dependency order" and DeviceKit.md section 16.3 "power-plane order", and neither says what the dependencies are. The registry (§19.1) is the only device list the kernel holds, and a child cannot stay powered behind a parent that is off; power domains, regulators and clocks are not in the tree, so they are supplied. tarwin-power and tarwin-device are both layer 4 (§36.1), so the dependency is within the layer.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1833, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
