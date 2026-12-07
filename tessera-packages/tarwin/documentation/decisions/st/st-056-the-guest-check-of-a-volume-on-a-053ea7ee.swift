import DocKit

/// DocKit conversion of `ST-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-056 — The guest check of a volume on a block device (trfs/tests/BlockGuest) hosts its…", path: "tarwin/decisions/st/st-056-the-guest-check-of-a-volume-on-a-053ea7ee")
enum DecisionST056TheGuestCheckOfAVolume053EA7EE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest check of a volume on a block device (`trfs/tests/BlockGuest`) hosts its virtio-blk driver in the guest's own address space, behind the same A.4 ring pair and `TrfsBlockLink` grants a user-space driver gets, and polls the device. The disk's first 64 blocks lie outside the partition; their first byte names the stage a boot runs, so three QEMU processes share one disk file. aarch64 uses the CPU AES cipher and rv64 the portable one, so the check runs on a QEMU without Zkne/Zknd.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20 requires the path but names no guest harness; a guest with one processor, no interrupts and no MMU cannot run a second address space, and what the check proves (mount, write, remount across boots, no plaintext or key at the driver or on the disk) does not depend on one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1663, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
