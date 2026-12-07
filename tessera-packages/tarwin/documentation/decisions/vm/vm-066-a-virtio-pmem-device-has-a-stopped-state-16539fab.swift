import DocKit

/// DocKit conversion of `VM-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-066 — A virtio-pmem device has a stopped-state record only while no backing flush is in flight.", path: "tarwin/decisions/vm/vm-066-a-virtio-pmem-device-has-a-stopped-state-16539fab")
enum DecisionVM066AVirtioPmemDeviceHasA16539FAB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A virtio-pmem device has a stopped-state record only while no backing flush is in flight. The record carries the flush queue's position and bus-master state; an active flush makes snapshot capture refuse the device, because the completion belongs to the host operation generation that started it and cannot be reconstructed from the guest-visible queue alone. Restoring a quiesced record repins the queue, restores its positions and then reapplies bus mastering, which schedules any retained work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §24.4 requires snapshots of complete machine state and §24.3 names virtio-pmem, but neither says how a persistent-memory flush that is asynchronous in the backing is represented. Treating an in-flight flush as unsnapshottable is exact; snapshotting only its device-visible active bit could complete or discard the wrong operation after restore.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2698, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
