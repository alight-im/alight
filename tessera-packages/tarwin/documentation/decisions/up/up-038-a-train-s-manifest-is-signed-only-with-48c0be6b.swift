import DocKit

/// DocKit conversion of `UP-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-038 — A train's manifest is signed only with a change log that records the train.", path: "tarwin/decisions/up/up-038-a-train-s-manifest-is-signed-only-with-48c0be6b")
enum DecisionUP038ATrainSManifestIsSigned48C0BE6B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train's manifest is signed only with a change log that records the train. `TrainSigningIdentity.sign(manifest:changes:)` decodes the manifest, runs `checkChangeLog` on the bytes of `TARWIN-CHANGES.md` for the train the manifest names, and returns `.changeLog(finding)` without signing unless the log conforms; `sign(manifest:)` is gone, so the package has no way to publish a train past the check. Bytes that are not a manifest are not signed either. Fixtures that sign invented trains (the tests, the benchmark, the soft-reboot probe's train) pass a log that records those trains. `tarwin-changes-check` stays as the standalone check of the log in the tree.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §33.6 says every train's changes are recorded; UP-025's tool enforced it only when something remembered to run it, and no train build did. The manifest signature is the one step every published train passes through, and it already names the train, so the requirement is held where it cannot be skipped.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2124, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
