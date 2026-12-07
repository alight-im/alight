import DocKit

/// DocKit conversion of `VM-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-051 — Section 24.3 requires virtio-blk with \"Multi-queue, discard, write-zeroes\" and does not…", path: "tarwin/decisions/vm/vm-051-section-24-3-requires-virtio-blk-with-multi-7874de32")
enum DecisionVM051Section243RequiresVirtioBlk7874DE32 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 24.3 requires virtio-blk with "Multi-queue, discard, write-zeroes" and does not say how many queues a machine's disk has, what the two commands do to an image that is a host file, or which images offer them. Each disk `HostMachine` composes has a request queue for each of the guest's processors (at most `VirtioBlock.queueLimit`, 64), each with its own interrupt vector beside the configuration vector. A writable image in a regular file offers discard and write-zeroes (`DiskImage` in `tvmm/Sources/TVMMLinux/Hosts.swift`): discard punches a hole, and is a successful no-op on a file system that cannot; write-zeroes with the unmap flag punches a hole and falls back to writing zeroes; write-zeroes without it zeroes the range keeping its storage (`FALLOC_FL_ZERO_RANGE`) and falls back to writing zeroes. Every range is checked against the image before the first is applied. A request holds at most 64 ranges of at most 2^16 sectors (32 MiB). Read-only images and images that are not regular files (a host block device) offer neither. A request's shape is now exactly what the configuration space tells the driver: `seg_max` 128 data segments of at most `size_max` 32 KiB, so at most 4 MiB of data, with the header and the status byte counted beside them. This replaces VM-012's "128 total descriptor segments" and its 1 MiB `SIZE_MAX`: the device advertised 1 MiB segments and 128 of them but refused a request whose total passed 1 MiB or whose segments with header and status passed 128, so a Linux guest's ordinary 1280 KiB read-ahead broke the queue. Requests still complete inside the notify on the machine's serialized device lane. Snapshots of machines composed before this (one queue) are refused as records of another machine. Images remain host files, not TRFS images.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A queue for each processor is what a guest's block layer maps its per-processor submission onto, and it costs nothing when the guest uses one. Discard is advisory in virtio, so an image on a file system without holes loses nothing by succeeding; write-zeroes is not, so it always ends with the range reading as zero, and only the unmap flag lets the storage go, as virtio 1.3 §5.2.6.2 allows. A block device or a read-only image offers neither because hole punching does not apply to the first and the second takes no writes. The range bounds keep one request's work bounded while letting a guest discard a large disk in few requests; the hole punch itself does not cost by the range's or the image's size (`diskImageDiscardBenchmark`). A driver that obeys the published limits must never be refused, so the published and the enforced shape are one pair of constants; 32 KiB segments keep the buffered read of one request at 4 MiB.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1916, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
