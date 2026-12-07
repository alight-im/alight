import DocKit

/// DocKit conversion of `ST-068` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-068 — The kernel's block client issues forced-unit-access writes and discards (section 20.1)…", path: "tarwin/decisions/st/st-068-the-kernel-s-block-client-issues-forced-unit-e8877fea")
enum DecisionST068TheKernelSBlockClientIssuesE8877FEA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        The kernel's block client issues forced-unit-access writes and discards (section 20.1); it issues no write-zeroes, zone operation or atomic write. (a) `TrfsMedia` gains `writeDurable` (one sector on stable media when it returns) and `discard` (advisory), both with defaults (write then flush; not told) so every existing medium is unchanged. (b) A publication's anchor is written with `writeDurable` after the flush of what it names: on a device whose limits state forced unit access `TrfsBlockIO.transferDurable` sends one `fua` command where it sent a write and a flush, one device command fewer per transaction; without it the write and the flush are sent as before. Recovery is the same in both: a torn anchor fails its checksum and the other anchor is selected. (c) `formatBlank` discards every sector after the two anchors before it writes the first anchor, so a crash between the two leaves a blank volume. (d) `TrfsSwapStore.discardAll` discards the swap extent once per boot, before the first frame: nothing in it outlives a boot (TRFS "Reserved extents"). Slots are not discarded as they are retired; a retired slot is rewritten by the next swap-out and a discard per slot would put a device command on the reclaim path. Committed sectors are never discarded, because TRFS 1 does not recycle them. (e) A discard grants the driver nothing, is confined to the partition, is not sent to a device whose limits do not state it or that was removed, and its failure changes nothing for the volume; a read-only mount discards nothing. (f) Write-zeroes is not used: a blank volume is two zero anchors as stored, so zeroing through the cipher would not make one, and no TRFS 1 operation needs a zeroed range (holes are absent pages). Zone operations are not used because the two anchors are rewritten in place, which a sequential zone does not allow; atomic writes are not used because TRFS states it does not rely on write atomicity. The three operations remain on the wire and in the scheduler for other clients. Verified by `TRFSBlockTests.BlockVolumeTests` (the power cut at every device write with forced-unit-access anchors, the command sequence of an anchor, the discards of format and of the swap extent) and measured by `testDiscardAndAnchorCommandsDoNotGrowWithLengthOrHistory`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2554, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
