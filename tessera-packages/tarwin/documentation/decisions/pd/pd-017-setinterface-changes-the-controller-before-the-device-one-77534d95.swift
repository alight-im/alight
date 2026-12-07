import DocKit

/// DocKit conversion of `PD-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-017 — setInterface changes the controller before the device: one Configure Endpoint command…", path: "tarwin/decisions/pd/pd-017-setinterface-changes-the-controller-before-the-device-one-77534d95")
enum DecisionPD017SetinterfaceChangesTheControllerBeforeThe77534D95 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `setInterface` changes the controller before the device: one Configure Endpoint command drops the endpoints of the setting being left and adds the new setting's, so the controller admits the new bandwidth or nothing changes; then SET_INTERFACE is sent, and if the device refuses, the controller is put back. Transfers queued on the endpoints being left complete as `cancelled`. Every interface starts in alternate setting 0 and a hub's interface cannot be changed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §10.2 names alternate settings without an order of operations. Telling the device first could leave it streaming to endpoints the controller refused to schedule; one command makes the controller's side atomic (xHCI §4.6.6).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2333, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
