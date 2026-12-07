import DocKit

/// DocKit conversion of `PD-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-062 — The NetworkInterface family (DeviceKit.md 11.2) is defined by drivers/usb-net's…", path: "tarwin/decisions/pd/pd-062-the-networkinterface-family-devicekit-md-11-2-is-bc3ebb26")
enum DecisionPD062TheNetworkinterfaceFamilyDevicekitMd11BC3EBB26 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `NetworkInterface` family (DeviceKit.md 11.2) is defined by `drivers/usb-net`'s `NetworkInterface` target until a shared package holds it: an endpoint carries what the interface is (hardware address, transmission unit range, number of queues, offload bits, whether it reports its link, whether it wakes on a pattern), `link()`, `counters()`, `setReceiveFilter` (promiscuous, and a list of group addresses or every group) and `framesWaiting(queue:)`, the stack's signal that a queue's ring has news. Frames never pass through the endpoint; they travel the network ring pair (Tarwin.md 21.4). A request on an interface that is leaving, stopped or unplugged answers `deviceRemoved`; on one whose device failed, `deviceNotResponding`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit.md 11.2 lists what the family carries (queues as ring pairs, link state, speed, offloads, filters, wake patterns) without a method surface, and no package defines it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2513, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
