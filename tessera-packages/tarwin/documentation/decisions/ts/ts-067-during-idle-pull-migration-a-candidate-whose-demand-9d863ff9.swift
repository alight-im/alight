import DocKit

/// DocKit conversion of `TS-067` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-067 — During idle-pull migration, a candidate whose demand fits the idle CPU is preferred…", path: "tarwin/decisions/ts/ts-067-during-idle-pull-migration-a-candidate-whose-demand-9d863ff9")
enum DecisionTS067DuringIdlePullMigrationACandidate9D863FF9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        During idle-pull migration, a candidate whose demand fits the idle CPU is preferred over an earlier dispatcher candidate whose demand does not, but demand never becomes a hard migration rejection: when no legal candidate fits, the first otherwise legal candidate in dispatcher order migrates.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.6 makes demand-aware lowest-energy placement a preference with a greatest-capacity fallback, while section 12.8 says idle CPUs pull movable work without defining how per-thread demand ranks candidate selection. Treating demand as hard would strand all work behind oversized threads; ignoring it entirely would migrate a thread the destination cannot provision even when another movable thread fits exactly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1428, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
