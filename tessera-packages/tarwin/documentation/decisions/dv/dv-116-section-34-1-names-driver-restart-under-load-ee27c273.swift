import DocKit

/// DocKit conversion of `DV-116` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-116 — Section 34.1 names \"driver restart under load with fault injection\" for the Devices…", path: "tarwin/decisions/dv/dv-116-section-34-1-names-driver-restart-under-load-ee27c273")
enum DecisionDV116Section341NamesDriverRestartEE27C273 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 34.1 names "driver restart under load with fault injection" for the Devices suite and does not say what the load, the device or the faults are. The on-target case `device.restart-under-load` (`conformance/guest/Sources/GuestCases/DeviceRestart.swift`, run by `conformance/check-device-restart-guest.sh` on the aarch64 QEMU machine) uses QEMU's virtio-blk function, modern interface only, below a PCI Express root port and behind the SMMUv3; the load is a client keeping the block layer's queue at its depth with generated writes and checked reads; the faults are ten failures of the driver instance in five ways: requests published and not taken, requests in the device, requests finished and not reported, a hung instance, and a descriptor outside the domain. The driver instance is an object of the guest image and not a process, its interrupt is polled, and the image does firmware's part (bus numbers, bridge window, BARs) itself. The same change makes the guest image compile the block layer, the kernel profile of the network layer, the restart composition and the virtio driver library on aarch64.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The function sits below a root port because QEMU gives a virtio function a function-level reset only as a PCI Express endpoint, and section 19.6 step 1 asks for that reset where it is available; a real disk and a real IOMMU make the two things the hosted tests can only simulate (the reset and the loss of DMA reach) observable. The five ways cover each place a request can be when its driver dies, plus the two failures section 19.6 names besides termination. An image-level driver object is what the guest suite can run today: no case in it starts a user process with a driver's handles, so the death of an address space and the manager's relaunch are not shown by this case and are named as its limits in `conformance/guest/README.md`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2684, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
