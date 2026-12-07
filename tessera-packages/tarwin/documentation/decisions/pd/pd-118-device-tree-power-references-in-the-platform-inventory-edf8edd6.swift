import DocKit

/// DocKit conversion of `PD-118` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-118 — Device-tree power references in the platform inventory.", path: "tarwin/decisions/pd/pd-118-device-tree-power-references-in-the-platform-inventory-edf8edd6")
enum DecisionPD118DeviceTreePowerReferencesInTheEDF8EDD6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Device-tree power references in the platform inventory. A `PlatformDependency` names its controller by firmware path and carries exactly the cells after the phandle (`clocks`, `resets`, `power-domains`, `interconnects`, `gpios` and `<purpose>-gpios`); the controller's `#...-cells` property decides how many cells each entry has and unknown or ambiguous phandles end the list after the entries already whole. A `<supply>-supply` is the regulator node's path and phandle, since that property has no cells. `pinctrl-N` carries each state node's phandle and firmware path in order. Entries of the firmware name lists are informational only. `powerControlName` hex-encodes the firmware resource identity into one injective spelling for `PowerControl` (DV-035); a supply prefix is the consumer's use and is not part of the regulator's spelling, so two supplies of one regulator share its resource. Power domains, interconnects, GPIO lines and pin-control states have no such name because `PowerControl` has no operation for them, but remain dependencies because they are firmware evidence a device driver needs before it touches its registers. (Tarwin.md 19.2; DeviceKit.md 9.2, 14.3)
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2614, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
