import DocKit

/// DocKit conversion of `PD-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-060 — Flow and errors in drivers/usb-net: received transfers whose frames have no posted…", path: "tarwin/decisions/pd/pd-060-flow-and-errors-in-drivers-usb-net-received-810221ad")
enum DecisionPD060FlowAndErrorsInDriversUsb810221AD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Flow and errors in `drivers/usb-net`: received transfers whose frames have no posted buffer are kept, and their lanes stay off the bus, until the stack posts buffers, so the device is held off by the bus instead of frames being dropped. A receive post has to be exactly the largest frame and unscattered; transmit frames may be scattered and are gathered once. Records with another epoch or queue, any offload, a size the device does not take or memory the frame memory refuses get no completion and are counted (`recordsRefused`), as the virtio network driver does. Frame records are taken from the ring only while fewer than `frameBacklog` of each kind are held and no completion is waiting for room. A transfer that fails gives its transmit frames back as completions and counts them lost; a halted endpoint is cleared through the ring's clear-halt operation and its transfers put back; eight consecutive failures on an endpoint, a refused recovery or a broken ring end the function with a `failed` event, and removal with `removed`, either way returning every transmit frame held. `suspend()` cancels the function's transfers and `resume()` puts them back; frames in a transfer cancelled by suspension are returned unsent. The receive filter (`setFilter`) uses the function's perfect multicast filters when the list fits and all-multicast otherwise.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec fixes the ring records, not the driver's policy between them and a slow or broken device.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2511, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
