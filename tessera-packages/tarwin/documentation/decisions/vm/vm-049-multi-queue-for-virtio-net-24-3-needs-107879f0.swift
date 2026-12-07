import DocKit

/// DocKit conversion of `VM-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-049 — \"Multi-queue\" for virtio-net (§24.3) needs what the spec does not spell out: a way for…", path: "tarwin/decisions/vm/vm-049-multi-queue-for-virtio-net-24-3-needs-107879f0")
enum DecisionVM049MultiQueueForVirtioNet24107879F0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "Multi-queue" for virtio-net (§24.3) needs what the spec does not spell out: a way for the guest to say how many pairs it uses and a rule for which pair a received frame goes to. `VirtioNet` (`tvmm/Sources/TVMM/NetworkPCI.swift`) follows virtio 1.3 §5.1: it offers the control virtqueue (the queue after the last pair) with receive-mode, station-address and, when it has more than one pair, multi-queue commands; a driver that did not negotiate the control queue or multi-queue can enable only the first pair. One pair is in use until the driver sets a count (1 to the device's pairs); a reset returns to one. Received frames are steered as virtio's automatic receive steering describes: a frame goes to the pair on which the guest last transmitted a frame of the same flow (`NetSteering`: a fixed table of 1024 slots indexed by a hash, symmetric in direction, of the IPv4/IPv6 addresses, protocol and TCP/UDP ports; one VLAN tag is looked through, fragments and other frames have no flow) and to the first pair otherwise, never to a pair past those in use. The device takes frames from its link one at a time and keeps the one it could not place (its queue has no buffer) until that queue gets one, so frames reach the guest in the order the link gave them and a full queue holds the link back instead of losing frames; a frame larger than the buffer offered for it is dropped, as on a link. The receive filter (`NetReceiveFilter`) is the driver's: the station address, broadcast, and the unicast and multicast tables and modes it set, with a table longer than 256 addresses kept as "all of that kind", which virtio allows; a command that is malformed or whose feature was not negotiated answers `VIRTIO_NET_ERR` and changes nothing, and a control chain with no writable byte for the answer stops the queue. The stopped-state record carries the pairs in use, station address, modes and tables; the steering table is not carried (it is relearned from the next frame of each flow). The KVM-hosted machine offers one pair per vCPU (at most `VirtioNet.pairLimit`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1914, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
