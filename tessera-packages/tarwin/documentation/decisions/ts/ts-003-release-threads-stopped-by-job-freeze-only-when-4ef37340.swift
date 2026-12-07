import DocKit

/// DocKit conversion of `TS-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-003 — Release threads stopped by Job.freeze only when their whole job ancestry is thawed…", path: "tarwin/decisions/ts/ts-003-release-threads-stopped-by-job-freeze-only-when-4ef37340")
enum DecisionTS003ReleaseThreadsStoppedByJobFreeze4EF37340 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Release threads stopped by `Job.freeze` only when their whole job ancestry is thawed; apply the same user-entry gate to a not-yet-started first thread.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Nested freezes and first entry are not enumerated in section 11.1, and either thread state must never permit user execution while frozen.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 521, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
