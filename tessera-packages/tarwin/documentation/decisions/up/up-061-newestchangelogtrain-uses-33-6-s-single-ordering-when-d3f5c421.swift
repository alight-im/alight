import DocKit

/// DocKit conversion of `UP-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-061 — newestChangeLogTrain uses §33.6's single ordering: when a second entry is older than…", path: "tarwin/decisions/up/up-061-newestchangelogtrain-uses-33-6-s-single-ordering-when-d3f5c421")
enum DecisionUP061NewestchangelogtrainUses336SSingleD3F5C421 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `newestChangeLogTrain` uses §33.6's single ordering: when a second entry is older than the first, the log is newest first and the first is answered without reading the trains below it; when the second is newer, the log is read to its end. This is only how the build finds the train no one named. Whether every entry is present, complete and ordered remains `checkChangeLog`'s whole-log judgement, and the window of the train then found is still derived by `changeLogTrainWindow` (UP-039). Measured: newest-train lookup and window derivation of newest-first and oldest-first logs of 52 and 3,400 entries in `tarwin-update-bench`. Tests: `ChangeLogWindowTests`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §33.6 permits the log to run newest first or oldest first, but requires one direction throughout. UP-039 made the window of a newest-first log cost only the entries down to the window, yet finding the newest train still scanned every train ever recorded before that derivation could begin. In the conforming order, once the second entry is older than the first no later entry can be newer, so reading further cannot change the answer; in the opposite order the last entry is the answer and the scan is inherent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2145, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
