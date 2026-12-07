import DocKit

/// DocKit conversion of `VM-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-068 — tvmm run --pmem <path>=<mib> gives the KVM-hosted machine one virtio-pmem device in PCI…", path: "tarwin/decisions/vm/vm-068-tvmm-run-pmem-path-mib-gives-the-kvm-692cdc12")
enum DecisionVM068TvmmRunPmemPathMibGives692CDC12 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tvmm run --pmem <path>=<mib>` gives the KVM-hosted machine one virtio-pmem device in PCI slot 27, a slot reserved for it whether or not the device is present, whose directly addressed guest memory begins at 1 TiB. The host file is the memory: tvmm creates one memory object of exactly the configured size, replaces its whole extent with the file through `MAP_SHARED`, and maps it read-write at that guest base. The backing file is locked for the machine while it runs, so one directly addressed memory is never two machines' memory at once. A new or empty backing file is made that size; a nonempty existing file must already be exactly that size and is never silently truncated or extended. The device's flush operation runs on a backing thread, performs `msync(MS_SYNC)` over the object and `fdatasync` on the backing, and has exactly one consumed result; reset waits for and consumes any operation of its generation. The PCI flush device is included in stopped-state shape; VM-069 carries the file's contents as machine memory in snapshots.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.3 names virtio-pmem but does not give the host backing file's size semantics, guest placement, durability implementation or snapshot boundary. Exact-size preservation follows persistent memory's meaning: bytes are the same memory across invocations, while resizing a nonempty file would destroy or invent memory. A dedicated backing thread keeps ownership of completion exact without blocking the machine device lane behind a large file's writeback or inventing host cancellation or partial completion. The backing-file boundary keeps host paths and descriptors outside the portable device protocol; the snapshot representation is VM-069.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2707, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
