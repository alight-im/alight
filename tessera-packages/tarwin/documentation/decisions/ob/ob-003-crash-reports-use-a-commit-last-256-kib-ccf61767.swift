import DocKit

/// DocKit conversion of `OB-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-003 — Crash reports use a commit-last 256 KiB TLV container carrying identity lengths…", path: "tarwin/decisions/ob/ob-003-crash-reports-use-a-commit-last-256-kib-ccf61767")
enum DecisionOB003CrashReportsUseACommitLastCCF61767 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Crash reports use a commit-last 256 KiB TLV container carrying identity lengths, signing source and mode, runtime code, fault address, registers and frame PCs. Identity and register data must fit whole; only the tail of a backtrace may be dropped, and that loss sets a truncation bit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.4 fixes the information but not its encoding. Complete mandatory evidence is safer than a partial report, while bounded frame truncation still leaves a report on small crash-handler buffers.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 393, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
