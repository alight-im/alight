import DocKit

/// DocKit conversion of `VM-059` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-059 — Section 24.3's socket device offers connections of messages only to a guest that…", path: "tarwin/decisions/vm/vm-059-section-24-3-s-socket-device-offers-connections-221e5a84")
enum DecisionVM059Section243SSocketDevice221E5A84 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.3's socket device offers connections of messages only to a guest that accepted the feature, and its IOMMU's fault reports only to a ready driver. The socket switch is now told what the guest accepted: `VsockHost.guestAccepted(seqpacket:)` is a requirement the device model calls when the accepted features change and on reset, `TvmmVsockSwitch.guestTakesMessages` holds it (false until told), and `open(guestPort:stream:messages: true)` returns false, the stream left to the caller, for a guest that does not take messages; before, the request was queued, the device refused it on its way to the guest and the guest's receive queue broke. `IommuBackend.drainEvents` writes a host fault into the driver's event buffers only while the transport is ready (DRIVER_OK written, FAILED not): a fault that arrives earlier stays in the device's bounded queue of 64 and is delivered when the driver becomes ready; one that arrives after FAILED stays until reset drops it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The switch, not the device, decides what is offered, so it has to know; refusing at `open` leaves the host program's connection to be closed the way one to a port nothing listens on is, where breaking the queue took down every socket of a guest that did nothing. Virtio 1.3 section 3.1.1 forbids a device to consume buffers before DRIVER_OK. Both were findings of the `tvmm-vsock` and `tvmm-iommu` fuzz targets.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1924, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
