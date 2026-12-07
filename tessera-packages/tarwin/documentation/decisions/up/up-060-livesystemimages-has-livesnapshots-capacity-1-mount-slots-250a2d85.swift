import DocKit

/// DocKit conversion of `UP-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-060 — LiveSystemImages has LiveSnapshots.capacity + 1 mount slots and LiveSnapshots.capacity…", path: "tarwin/decisions/up/up-060-livesystemimages-has-livesnapshots-capacity-1-mount-slots-250a2d85")
enum DecisionUP060LivesystemimagesHasLivesnapshotsCapacity1Mount250A2D85 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LiveSystemImages` has `LiveSnapshots.capacity + 1` mount slots and `LiveSnapshots.capacity + 2` pages of storage: one anchor probe page and one mount scratch page for each slot. The extra mount slot is transient: when the logical snapshot table is full but its current snapshot has no process, the replacement still has to be measured and mounted before activation may reuse that current entry. At most sixteen roots remain mounted once activation has retired the unused one. Measured: `live snapshot mount and unmount beside` one and sixteen mounted snapshots in `tarwin-update-bench`. Test: `LiveSystemImagesTests.aFullTableWithAnUnusedCurrentSnapshotStillActivatesANewSnapshot`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        UP-008 bounds the logical table at sixteen snapshots, but the platform's mount table was given the same bound. In the one full-table case activation is meant to permit, the unused current entry is not retired until after the new root has been measured and mounted, because unmounting the running image before the replacement is known to exist could leave new processes without a system image. The activation therefore needs seventeen mounts for a moment even though it never tracks seventeen logical snapshots; without the transient slot the operation the table admits was always refused as absent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2144, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
