import DocKit

/// DocKit conversion of `ST-055` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-055 — The swap file is a regular TRFS file with a reserved extent (TRFS.md, \"Reserved…", path: "tarwin/decisions/st/st-055-the-swap-file-is-a-regular-trfs-file-bca36ab4")
enum DecisionST055TheSwapFileIsARegularBCA36AB4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The swap file is a regular TRFS file with a reserved extent (TRFS.md, "Reserved extents"): record tag 5 and index tag 5 name a run of sectors taken from the unused end of the volume in one transaction without writing them. Extent sectors are in no snapshot's contents, are not hashed or flushed, and are read and written in place by the writable mount incarnation that looked the extent up. `TrfsSwapStore` lays fixed-stride slots over the extent, so the memory manager's `SwapLedger` slot number is the placement; `trfsSwapOut`/`trfsSwapIn` join the ledger's encryption to the volume, and a failed write retires the slot. `openExtent` uses the last boot's extent again when it is long enough.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.7 requires swap frames "written to an encrypted swap file on TRFS" and neither it nor §20 says how a file whose sectors are rewritten for the whole uptime fits a format that never overwrites committed objects and never recycles sectors. A transaction per frame would exhaust the volume and cost two flushes per page-out; overwriting hashed data blobs would read as damage. An extent outside snapshot contents keeps every TRFS invariant: snapshots stay immutable, later allocation stays after the high-water mark, and a crash can only leave bytes that the lost boot key already made unreadable. A record tag on a regular file was chosen over a new inode subtype so existing readers of the namespace see an ordinary empty file. Frames reach the driver only through `TrfsMedia`, so §20.3 holds unchanged: ciphertext under the boot swap key, and under the volume key as well on an encrypted volume.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1662, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
