import DocKit

/// DocKit conversion of `ST-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-043 — The kernel's own TRFS volume reaches a block device through TRFSBlock: one serialized…", path: "tarwin/decisions/st/st-043-the-kernel-s-own-trfs-volume-reaches-a-3548ad84")
enum DecisionST043TheKernelSOwnTrfsVolume3548AD84 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel's own TRFS volume reaches a block device through `TRFSBlock`: one serialized `TrfsBlockChannel` per device owns the `BlockQueue` scheduler and the kernel halves of the A.4 ring pair, and runs one command at a time to its terminal status. `TrfsBlockIO` maps a 4,096-byte TRFS sector of one partition to whole device blocks (logical block size at most 4,096 bytes; a trailing fraction of a sector is outside the volume), stamps each request with the QoS class of the work it serves, and turns `flush` into the device flush barrier. A device with no flush command carries a writable volume only if its registration states it has no volatile write cache. The device owner supplies `TrfsBlockLink`: grant and terminal retirement of the one data span and the 16-byte vector list, wake, an untimed wait, and a fault report. A driver restart retires the old grants, advances the scheduler epoch and replays the same command on fresh rings; a malformed, stale or unknown completion completes nothing and reports a fault; removal ends the command and every later one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §20.1 puts block rings in the kernel block layer and §20.3 requires that buffers are encrypted before they reach the driver, but neither says how the in-kernel file system submits its own I/O. `TrfsMedia` is synchronous and a `TrfsVolume` is serialized, so one outstanding command matches the client; concurrent client I/O stays on `PortBlockQueue`. Keeping grant, wait and quarantine behind one protocol leaves IOMMU and scheduler integration a linking exercise, and the only bytes a driver can reach are the ciphertext staging pin and the vector list. Flush is never assumed: TRFS's publication order depends on it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1650, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
