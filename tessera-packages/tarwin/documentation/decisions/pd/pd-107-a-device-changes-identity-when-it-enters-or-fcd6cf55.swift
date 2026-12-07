import DocKit

/// DocKit conversion of `PD-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-107 — A device changes identity when it enters or leaves its update mode, so the mode switch…", path: "tarwin/decisions/pd/pd-107-a-device-changes-identity-when-it-enters-or-fcd6cf55")
enum DecisionPD107ADeviceChangesIdentityWhenItFCD6CF55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        A device changes identity when it enters or leaves its update mode, so the mode switch is not hidden behind one endpoint: the run-time interface's endpoint only offers `prepare()`, the device leaves the bus, and the update-mode device is a new node with a new driver instance and endpoint. An update ending with the device restarting is reported as `written(restarts: true)`, and `state()` keeps answering after the device left so the client reads that outcome. A device removed after it took the whole image and began to commit counts as written; removed earlier, as `failed(.transport)`. Verified by `DriverTests.testADeviceIsUpgradedFromItsRunningFirmware`, `testADeviceThatLeavesWhileItCommitsHasItsImage`, `testADeviceUnpluggedWhileWritingFails`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2603, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
