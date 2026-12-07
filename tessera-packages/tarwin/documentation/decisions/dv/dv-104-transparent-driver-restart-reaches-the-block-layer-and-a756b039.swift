import DocKit

/// DocKit conversion of `DV-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-104 — Transparent driver restart reaches the block layer and the network stack through…", path: "tarwin/decisions/dv/dv-104-transparent-driver-restart-reaches-the-block-layer-and-a756b039")
enum DecisionDV104TransparentDriverRestartReachesTheBlockA756B039 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Transparent driver restart reaches the block layer and the network stack through `tarwin-device/restart-paths` (`TarwinDeviceRestartPaths`), a package of its own because `tarwin-block` and `tarwin-net` depend on `tarwin-device`. `DeviceDataPaths` records which queues stand behind which IOMMU group (a block queue, or an interface with its receive queue count, each under the name its owner chose) in caller-pinned records chained from a hash of the group, so a restart visits only its own device's paths. `DeviceDataPathHardware` is the `DeviceRestartHardware` of DV-102 over them. Step 2 of section 19.6 stops every path (`PortBlockQueue.stop`, `InterfaceTxQueue.stop`, `InterfaceRxQueue.stop`): requests and unsent packets stay where they are and nothing completes. Step 3 runs for a path once the composition says the replacement attached its rings: `PortBlockQueue.recover(removed: false)` moves the queue to a new epoch with every unanswered request scheduled again in acceptance order; an interface's transmit and receive queues recover (packets the failed instance held finish as lost in flight, which section 19.6 leaves to TCP; posted receive buffers come back) and `InterfaceRegistration.restart()` advances the interface epoch once. The table keeps a phase per path (`running`, `kept`, `ended`), so a step that is asked again does only what is left and no queue moves two epochs for one restart. The old instance's drain those `recover` functions ask about is answered true: the restart table calls step 3 only after the group's DMA was retired and the device reset. A path attached while its device waits for a replacement holds nothing the failed instance saw and is left running. The composition supplies `DeviceDataPathMachine`: each queue under its own serialization, whether the replacement attached, where retired packets and reclaimed buffers go, and the stream gap of step 4, which stays with the stream subsystem (`tarwin-syscall/streams` gives a stream's loss to its device end only). Lock order: device lock, restart table lock, path table lock, a queue's serialization; so nothing holding a queue's serialization may take the device lock (a block operation's buffers are retired after the queue is let go).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2621, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
