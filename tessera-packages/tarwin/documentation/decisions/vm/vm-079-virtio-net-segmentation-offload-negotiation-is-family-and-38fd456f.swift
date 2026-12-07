import DocKit

/// DocKit conversion of `VM-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-079 — virtio-net segmentation offload negotiation is family- and direction-exact.", path: "tarwin/decisions/vm/vm-079-virtio-net-segmentation-offload-negotiation-is-family-and-38fd456f")
enum DecisionVM079VirtioNetSegmentationOffloadNegotiationIs38FD456F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        virtio-net segmentation offload negotiation is family- and direction-exact. `GUEST_TSO6`, `GUEST_ECN` and `HOST_ECN` are independent feature bits; either receive TSO bit requires receive checksum, receive ECN requires at least one receive TSO family, host ECN requires at least one host TSO family, and the PCI backend validates the whole requested feature relation before accepting `FEATURES_OK`. On receive, a large TCP packet is whole only for the negotiated IP family, and an ECN-marked one is whole only with receive ECN; otherwise the device divides it into ordinary segments whose IP headers carry the marks. The receive virtio header's GSO type carries the ECN bit beside the TCP/IPv4 or TCP/IPv6 family.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 names virtio-net offloads but the virtio contract makes every checksum/TSO/ECN bit optional and dependent. Treating TSO4 evidence as TSO6, or delivering an ECN-marked large packet whole to a driver that did not take ECN, would give the guest bytes it did not agree to interpret; silently dropping the marks would violate the network's own transport semantics. Exact dependency validation is required at negotiation because later queue traffic cannot safely repair a contradictory feature set. Tests: `NetworkPCI` negotiation and host-ECN transmit cases, `NetworkReceive` TCP/IPv6 whole-packet and ECN publish/segment cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 20, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
