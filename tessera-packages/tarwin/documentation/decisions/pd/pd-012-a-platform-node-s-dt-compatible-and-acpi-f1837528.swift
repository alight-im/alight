import DocKit

/// DocKit conversion of `PD-012` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-012 — A platform node's dt.compatible (and acpi.cid) is published as a string when there is…", path: "tarwin/decisions/pd/pd-012-a-platform-node-s-dt-compatible-and-acpi-f1837528")
enum DecisionPD012APlatformNodeSDtCompatibleF1837528 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A platform node's `dt.compatible` (and `acpi.cid`) is published as a string when there is one identity and as an array when there are several; a match dictionary is tried against one view per identity, most specific first, in which the property is that single string, and the index of the first matching view is the match's rank. `acpi.cid` is absent from the `_HID` view.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md A.2 match forms compare one value, while a device tree node lists several `compatible` strings and matching by any of them is required (section 10.4). The rank lets the manager prefer the driver naming the device itself over one naming a fallback.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2328, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
