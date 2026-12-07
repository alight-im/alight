import DocKit

/// DocKit conversion of `VM-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-044 — A §24.4 snapshot is three files in the machine's snapshot directory, named by the…", path: "tarwin/decisions/vm/vm-044-a-24-4-snapshot-is-three-files-in-45a0db78")
enum DecisionVM044A244SnapshotIsThree45A0DB78 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A §24.4 snapshot is three files in the machine's snapshot directory, named by the snapshot's 64-bit identifier (`tvmm/Sources/TVMM/Snapshot.swift`): the guest memory image, where a file offset is the offset into guest RAM and all-zero pages of a full capture stay holes; the stopped CPU and device records as the canonical migration state stream (epoch = identifier) ending in its finish frame; and a fixed-size manifest (shape, parent, state length and SHA-256, its own SHA-256) written under a pending name, synchronized after both data files are durable, and renamed into place without replacing. The rename is the commit: any earlier failure removes the files and leaves no snapshot. An incremental snapshot clones its parent's memory image through the volume and rewrites only the runs of the dirty bitmap accumulated since the parent, so its cost follows the dirty pages, not guest memory or the number of earlier snapshots, and because a TRFS clone shares extents rather than referring to its source, any snapshot of a chain can be deleted alone; `parent` in the manifest is a record of origin, never a dependency. Capture takes the machine's `Checkpoint` in its stopped phase and moves it to captured only with the commit. Restore verifies the manifest and the whole state stream before the target machine is touched. tvmm reaches the directory through `TvmmSnapshotVolume` (create, clone, resize, positional read/write, synchronize, no-replace rename, remove); `LinuxSnapshotDirectory` binds it to a Linux host directory, where clone is the file system's reflink and is refused, never replaced by a copy, where there is none.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the mechanism (TRFS clones, incremental) but no layout. A flat image makes the increment exactly "clone, then write the dirty pages" and restore a sequential read; reusing the migration state stream keeps one definition of complete stopped state; manifest-last gives a single durable commit point without a journal. A delta chain was rejected: restore and deletion would cost more as history grows.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1909, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
