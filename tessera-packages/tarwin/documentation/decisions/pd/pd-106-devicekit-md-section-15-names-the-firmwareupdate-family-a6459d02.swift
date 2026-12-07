import DocKit

/// DocKit conversion of `PD-106` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-106 — DeviceKit.md section 15 names the FirmwareUpdate family and its client (the update…", path: "tarwin/decisions/pd/pd-106-devicekit-md-section-15-names-the-firmwareupdate-family-a6459d02")
enum DecisionPD106DevicekitMdSection15NamesTheA6459D02 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        DeviceKit.md section 15 names the `FirmwareUpdate` family and its client (the update service) but not its operations. `FirmwareUpdateDevice` (in `drivers/usb-dfu`, beside the first driver that offers it) defines one endpoint per update path of a device: a description (path name, mode `application` or `update`, vendor, product, revision, number of targets, whether it writes and reads), `state()`, `prepare()`, `beginWrite(target:bytes:)` and `write`, `beginRead(target:)` and `read(atMost:)`, and `cancel()`. No operation waits for the device; `write` takes what the driver has room for and says how much. The image's length is stated at `beginWrite`, since several paths (DFU among them) end an image with an explicit step. Policy, signature checks and consent stay with the update service (17.4); the driver moves bytes. Verified by `UsbDfuTests.NodeDriverTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2602, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
