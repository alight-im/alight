import DocKit

/// DocKit conversion of `UP-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-039 — The trains whose boot information blocks the kernel of train T accepts (§33.4) are the…", path: "tarwin/decisions/up/up-039-the-trains-whose-boot-information-blocks-the-kernel-05172fcd")
enum DecisionUP039TheTrainsWhoseBootInformationBlocks05172FCD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The trains whose boot information blocks the kernel of train T accepts (§33.4) are the up-to-52 trains `TARWIN-CHANGES.md` records ending at T, and the train a build is (§33.1) is the newest train that log records unless the build names an older one. `changeLogTrainWindow(_:endingAt:)` derives the window from the log's `## YY.M.W` entries in either order; a newest-first log is read only down to the window's oldest train. The build-tool plugin `RunningTrain` runs `tarwin-train-window <TARWIN-CHANGES.md> <output> [YY.M.W]` in every build of `TarwinUpdate`, which reads only the entry headings (whether each entry says what §33.6 requires stays a signing check, UP-015, so a build does not cost more as the log grows) and generates `runningTrainWindow`; `runningTrain` is its last train, `admitRunningBootBlock` judges the block a kernel was entered with against it, `TrainWindow.withHistory` hands it to TarwinBoot's `bootTrainAccepted` and `readHandoff` in the form they take, and `acceptHostedSoftReboot(memory:window:…)` uses it by default. `TrainSigningIdentity.sign(manifest:changes:)` signs a manifest only when the trains it lists are the ones the log gives for its train (`.trainWindow` otherwise), so the window a device learns from a train is the one that train's kernel was built with. The train version, its windows and the change log moved to the module `TarwinUpdateVersion`, which `TarwinUpdate` re-exports, so the tool does not depend on the module it generates for; a freestanding compile runs the tool first and compiles `TarwinUpdateVersion` before `TarwinUpdate` (`tests/SoftRebootProbe/build.sh` does). A host test holds `runningTrain` to TarwinBoot's `TarwinTrainVersion.current`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §33.4 needs the exact sequence of released trains: weeks per month are not calendar arithmetic, and UP-002 left the sequence to "the release pipeline" without saying where it is kept. §33.6 already requires a record with one entry per train, so that record is the sequence; a second list would have to be kept in step with it by hand. Before this no source held a window: a kernel could only be given a history of its own train, so from the second train on the kernel entered by a soft reboot would have refused the previous train's block. Generating in the build, as UP-037 does for the call table, leaves no checked-in value to go stale.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2125, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
