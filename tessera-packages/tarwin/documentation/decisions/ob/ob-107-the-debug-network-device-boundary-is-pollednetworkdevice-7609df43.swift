import DocKit

/// DocKit conversion of `OB-107` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-107 — The debug network device boundary is PolledNetworkDevice: fixed caller scratch in, one…", path: "tarwin/decisions/ob/ob-107-the-debug-network-device-boundary-is-pollednetworkdevice-7609df43")
enum DecisionOB107TheDebugNetworkDeviceBoundaryIs7609DF43 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The debug network device boundary is `PolledNetworkDevice`: fixed caller scratch in, one Ethernet frame out, no allocation, interrupts or unbounded waits. `PolledVirtioNet` implements it for a version 1 virtio-net device over MMIO or PCI. Reset drops the process network driver's queues; feature negotiation requires VERSION_1 and MAC and accepts only ACCESS_PLATFORM, STATUS and MTU in addition. The device configuration is read in one generation-stable snapshot, the MAC must be a nonzero unicast address, and a negotiated MTU caps the driver's frame extent at no more than the endpoint's 1,514 bytes. Eight receive descriptors and one synchronous transmit descriptor use fixed work pages: receive and transmit split-ring control pages, eight 1,536-byte receive slots each beginning with the modern twelve-byte virtio-net header, and one transmit page. Interrupts are suppressed; receive slots are reposted only after their complete frame is copied out, and transmit publication is one release-indexed descriptor followed by a bounded used-ring wait. A queue geometry, configuration, completion identifier, length, device-reset or timeout contradiction permanently fails the device rather than delivering torn debugger input or pretending a frame was emitted.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires a network transport for the stopped-machine debugger, and OB-101 to OB-104 define the wire and protocol endpoint but not a device that can carry it. The ordinary virtio-net driver is a process-network component and cannot run while every CPU is stopped. The debug driver therefore implements the small exact subset the endpoint needs: raw Ethernet frames with checksums already supplied by the TCP layer, one fixed queue pair, fixed bus-accessible memory and no segmentation, checksum offload, multi-queue or control queue. Reposting after copying keeps shared ring memory from being reused under the consumer; failing closed is required because a torn debugger byte stream or an unreported transmit failure would make the remote protocol's own recovery reasoning false. The host tests exercise MMIO and PCI bring-up, exact frame transmission and reception, receive-slot reuse beyond one ring revolution, MTU enforcement, malformed completions and bounded silence; the scale benchmark measures round trips after a long packet history.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3096, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
