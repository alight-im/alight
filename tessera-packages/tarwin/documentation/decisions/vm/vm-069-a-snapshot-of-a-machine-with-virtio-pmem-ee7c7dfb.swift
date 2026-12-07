import DocKit

/// DocKit conversion of `VM-069` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-069 — A snapshot of a machine with virtio-pmem carries the backing file's bytes in <id>.pmem…", path: "tarwin/decisions/vm/vm-069-a-snapshot-of-a-machine-with-virtio-pmem-ee7c7dfb")
enum DecisionVM069ASnapshotOfAMachineWithEE7C7DFB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A snapshot of a machine with virtio-pmem carries the backing file's bytes in `<id>.pmem`, separate from the RAM image. Slot 27 is reserved even in machines without persistent memory, so that bit of the shape's required devices unambiguously makes the file part of the snapshot format; restore verifies that it exists and the target backing accepts it only at exactly the memory's size. Capture uses the file system's clone where it has one, otherwise copies data extents with holes left holes. Restore puts the memory in place before device state can make the flush queue live again, and discards what the backing held since the snapshot. Every snapshot carries the memory in full because the hypervisor's dirty log covers RAM, not the file-backed direct aperture; where clones exist the full capture still shares unchanged extents.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires snapshots of complete machine state but does not say how persistent memory outside RAM is represented. Treating it as memory rather than a disk follows virtio-pmem's meaning and keeps the RAM image's offset format unchanged. Full capture is the only truthful boundary without dirty tracking of direct file memory; clone-first capture keeps the cost proportional to written extents on TRFS-like file systems rather than to the aperture size.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2708, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
