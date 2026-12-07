import DocKit

/// DocKit conversion of `PD-108` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-108 — USB DFU specifics the DeviceKit spec leaves open.", path: "tarwin/decisions/pd/pd-108-usb-dfu-specifics-the-devicekit-spec-leaves-open-5c349d58")
enum DecisionPD108UsbDfuSpecificsTheDevicekitSpec5C349D58 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        USB DFU specifics the DeviceKit spec leaves open. Blocks are the smaller of the device's wTransferSize and `UsbDfuConfiguration.blockBytes`, numbered from 0. The driver asks DFU_GETSTATUS after every block and waits bwPollTimeout before the next request, through a deadline the driver's process keeps, never by sleeping; a device that stays busy for `pollLimit` answers is given up. After DFU_DETACH the driver resets the device itself unless bitWillDetach is set; after manifestation it resets a device that is not manifestation tolerant, also when the device stops answering status requests then. A refusal is reported with the device's bStatus and the device is returned to dfuIDLE with DFU_CLRSTATUS or DFU_ABORT, as is a device found in another state at start; one that will not settle within `settleLimit` rounds fails the start. A run-time interface is ready even if it answers no status request. A functional descriptor of 7 bytes (DFU 1.0) is accepted. Suspend is refused during an update, and `prepareForRemoval` lets one finish. Verified by `UsbDfuTests.DriverTests` and `FunctionTests`; cost per block is flat (`ScaleTests`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2604, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
