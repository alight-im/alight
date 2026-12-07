import DocKit

/// DocKit conversion of `TS-075` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-075 — CPUAccountingMachine pairs both identities in an execution-boundary hook: the…", path: "tarwin/decisions/ts/ts-075-cpuaccountingmachine-pairs-both-identities-in-an-execution-c0f3f3a6")
enum DecisionTS075CpuaccountingmachinePairsBothIdentitiesInAnC0F3F3A6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `CPUAccountingMachine` pairs both identities in an execution-boundary hook: the architectural executing thread and the charging accounting subject. A close whose either identity differs from the open, or an idle/zero transition while a run is still open, latches accounting failure instead of validating only the charging half.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.5 and 17.1 distinguish execution from charging only for synchronous-IPC donation and require exact CPU-time accounting, but do not state which identity errors the adapter must detect. Checking both is the narrow fail-closed reading: accepting a wrong executing thread would pair one frame's execution with another frame's accounting boundary, while checking only execution would miss the donation errors already covered by TS-071.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1436, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
