import DocKit

/// DocKit conversion of `VM-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-047 — A snapshot of a machine (§24.4) holds its disks: \"complete machine state\" is not…", path: "tarwin/decisions/vm/vm-047-a-snapshot-of-a-machine-24-4-holds-cf129394")
enum DecisionVM047ASnapshotOfAMachine24CF129394 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A snapshot of a machine (§24.4) holds its disks: "complete machine state" is not complete when the disks the guest's memory describes can move on without it. `TvmmSnapshotShape.disks` is a mask of the disks captured, one bit per disk index, and is part of the manifest (now version 2, 120 bytes: the mask follows the state length) and so of the shape a restore must match. For each set bit the store has the machine put the disk's content in the volume as `<identifier>.disk<index>` (`TvmmSnapshotSource.captureDisk`) after the memory image and state stream and before the manifest, makes it durable, and on restore, after memory and state, has the machine take it back (`TvmmSnapshotTarget.applyDisk`). A capture that fails removes them with the rest; a restore finds every disk file before it touches the machine (`.corrupt` otherwise); `remove` deletes the disk files its manifest names, or every name there could be when the manifest cannot be read. On the Linux host (`DiskImage.capture`/`revert`, `tvmm/Sources/TVMMLinux/Hosts.swift`) every disk the guest can write is captured; a read-only one is not. The capture is the file system's clone (FICLONE) where the volume is a `LinuxSnapshotDirectory` on a file system that has one, and otherwise a copy of the image's data runs (`SEEK_DATA`/`SEEK_HOLE`) with all-zero chunks skipped, so its holes stay holes. Reverting requires a capture of the image's size, clones it onto the image where it can, and otherwise copies the capture's data runs and punches holes for the rest (written zeroes where the image cannot have holes); over a volume that cannot tell data from holes it reads the whole capture. Both run with the machine stopped or not yet run: the disk backend completes each request inside the call that made it, so none is in flight. `tvmm run --restore` therefore puts each writable volume back as it was at the snapshot and discards what it holds now.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires snapshots of complete machine state; VM-046 left the disks out, so a snapshot was only usable while nothing else wrote its volumes. Each snapshot takes a whole clone of each disk rather than an incremental one: with clones that costs nothing per byte, and without them the copy follows the image's data, not its size (`diskImageCaptureBenchmark`: the same 4 MiB of data costs the same in a 16 MiB and a 64 GiB image). Proven by `snapshotHoldsTheMachinesDisksAsTheyWereWhenItWasTaken`, `snapshotWithoutEveryDiskIsNoSnapshot` (`tvmm/tests/TVMMTests/Snapshot.swift`), `diskImageIsCapturedWithItsHolesAndRevertedToWhatWasCaptured` and, on a Linux guest writing its disk, `linuxGuestAtWorkIsSnapshottedIncrementallyAndEachSnapshotRestores` (`tvmm/tests/TVMMTests/LinuxSnapshot.swift`): a machine restored from the earlier snapshot finds its disk as it was then, not as the later machines left it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1912, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
