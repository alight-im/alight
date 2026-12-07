import DocKit

/// DocKit conversion of `UP-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-058 — LiveSnapshots holds one system-image root in at most one entry.", path: "tarwin/decisions/up/up-058-livesnapshots-holds-one-system-image-root-in-at-bd31a3ab")
enum DecisionUP058LivesnapshotsHoldsOneSystemImageRootBD31A3AB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `LiveSnapshots` holds one system-image root in at most one entry. Activating a root that is already live makes that entry current: processes already running from it keep their bindings and are current again, the entry is not duplicated, and the superseded current entry is retired at once when it has no processes. The activation preflight therefore permits reusing a live root even when every table entry is live. `LiveSystemImages` measures an already mounted root again when it becomes current, but keeps one mount ownership for it rather than one per activation, so its last retirement unmounts it exactly once. Measured: `snapshot reactivation` at two and sixteen live snapshots in `tarwin-update-bench`. Tests: `LiveActivationTests.activatingASnapshotStillInUseReusesItsEntry`, `aFullTableStillReactivatesASnapshotItHolds`, and `LiveSystemImagesTests.reactivatingAMountedSnapshotReusesItAndRetiresItOnce`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 says running applications continue on the old snapshot and that the old snapshot is retired when no process uses it. It does not say what happens when a later train carries the same image again (the ordinary roll-forward way to revert content). Treating the bits as a new snapshot would spend another bounded entry for no distinct storage, make the processes already on those bits look non-current even though they run exactly the image being activated, and eventually require several retirements of one mount before it could be unmounted. One entry per root is the smallest semantics that preserves the spec's process-oriented retirement rule.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2143, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
