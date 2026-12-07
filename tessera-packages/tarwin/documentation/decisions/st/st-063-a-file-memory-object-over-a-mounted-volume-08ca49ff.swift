import DocKit

/// DocKit conversion of `ST-063` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-063 — A file memory object over a mounted volume is one *version* of a file: its contents in…", path: "tarwin/decisions/st/st-063-a-file-memory-object-over-a-mounted-volume-08ca49ff")
enum DecisionST063AFileMemoryObjectOverA08CA49FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A file memory object over a mounted volume is one *version* of a file: its contents in one volume snapshot at one size (`KernelFileMemory`, `trfs/kernel`). The identity the memory manager gets from `acquireFileMemory` names the version, not the File, and is never used twice. Every mapping made while no File call changed the file shares one version, which outlives its mappings with its cached pages until the file changes or the table needs the record (the version unmapped longest goes first). A File call that changes the file (write, resize, allocate, clone into it, truncating open) ends the version for new mappings; existing mappings keep it. A version acquired through a File handle with Write writes its changed pages into the file as it then is, cut at the file's length, and afterwards reads the file's head; a page is the unit of last-writer-wins between a mapping and a File call. Before a File call takes the mount the kernel flushes every written mapping of that file (`FileCallMachine.flushFileMemory`), so a read through the File sees what mappings stored and `File.sync` fails `IoFailed` when a mapped page could not be written. A file is not cut below the size of any mapped version (`Busy`). Lock order is pager, then mount; a mount is not taken twice by one thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 20.3 makes the pager supply file memory objects and section 13.3 gives the memory manager a fixed backing identity and size per mapping; LibTessera says Write mappings reach the file and names `Busy` for a mapped resource, and neither says what a mapping shows after a File call changes the file. A version per change keeps the memory manager's identity immutable, loses no byte written through either path, and costs nothing that grows with the number of mapped files.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2549, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
