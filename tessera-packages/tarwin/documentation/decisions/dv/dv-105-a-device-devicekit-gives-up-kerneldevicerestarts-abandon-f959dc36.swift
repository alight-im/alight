import DocKit

/// DocKit conversion of `DV-105` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-105 — A device DeviceKit gives up (KernelDeviceRestarts.abandon) ends its data paths exactly…", path: "tarwin/decisions/dv/dv-105-a-device-devicekit-gives-up-kerneldevicerestarts-abandon-f959dc36")
enum DecisionDV105ADeviceDevicekitGivesUpKerneldevicerestartsF959DC36 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        A device DeviceKit gives up (`KernelDeviceRestarts.abandon`) ends its data paths exactly as a removed one does (section 19.6 step 5): every block operation becomes `removed` and every packet `deviceRemoved`, and the queues refuse new work. Section 19.6 names no status for a device that is present but will not be served; `BlockStatus` and `TxDisposition` have no other terminal for it, and to a client the two cases are the same: the device is gone for good. The owner is told through `blockEnded` and `networkEnded`, releases the operations from its own context, destroys the queue and detaches the path. When a device has a block queue and an interface, `DeviceDataPaths.budget(of:)` gives the shorter budget of rule 6 (storage); a group with no path gets nil and the composition chooses by the device's family.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2622, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
