import DocKit

/// DocKit conversion of `TS-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-038 — Exception routing collects job exception channels beginning with the process's owning…", path: "tarwin/decisions/ts/ts-038-exception-routing-collects-job-exception-channels-830aa89b")
enum DecisionTS038ExceptionRoutingCollectsJobExceptionChannels830AA89B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exception routing collects job exception channels beginning with the process's owning job and then each parent job nearest-first. A zero channel is absent and skipped without terminating the chain, while the system crash handler remains separate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.4 says each ancestor job receives the exception but does not define whether the owning job is included. A process belongs to its job, so omitting that job would make a job exception channel unreachable for its own processes; skipping absent channels preserves the specified fallback order without inventing a blocking error.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 864, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
