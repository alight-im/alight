import DocKit

/// DocKit conversion of `UP-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-025 — tarwin-changes-check <YY.M.W> [path] is the build step for §33.6: it runs…", path: "tarwin/decisions/up/up-025-tarwin-changes-check-yy-m-w-path-is-eb4e2e0a")
enum DecisionUP025TarwinChangesCheckYyMWEB4E2E0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-changes-check <YY.M.W> [path]` is the build step for §33.6: it runs `checkChangeLog` on `TARWIN-CHANGES.md` (by default the log beside the kernel packages, found relative to the tool's source) for the train being built and exits nonzero naming the missing entry or heading.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §33.6 requires every train to state nine things; a validator that no build runs enforces nothing. The train is an argument because the build, not the log, knows which train it is producing.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2111, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
