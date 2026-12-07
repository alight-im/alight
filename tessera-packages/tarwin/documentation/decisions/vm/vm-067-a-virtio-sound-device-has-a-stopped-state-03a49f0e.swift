import DocKit

/// DocKit conversion of `VM-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-067 — A virtio-sound device has a stopped-state record only while every PCM stream remains in…", path: "tarwin/decisions/vm/vm-067-a-virtio-sound-device-has-a-stopped-state-03a49f0e")
enum DecisionVM067AVirtioSoundDeviceHasA03A49F0E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A virtio-sound device has a stopped-state record only while every PCM stream remains in its initial idle state. That record carries the four virtqueue positions and bus-master state. Once any stream-control transition has committed, tvmm does not snapshot the device: the host audio service owns the matching stream resource, and the device-local half cannot be carried truthfully without a host-audio state protocol. Event buffers and I/O heads already posted to the device remain represented by their virtqueues and are not host stream state by themselves.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.4 requires complete machine snapshots and §24.3 routes virtio-sound through the host audio service, but the specification does not define a snapshot protocol for that service. The exact conservative boundary is therefore the construction state in which the service can own no stream resource; carrying configured or started stream state without the service half would silently change the machine after restore.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2706, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
