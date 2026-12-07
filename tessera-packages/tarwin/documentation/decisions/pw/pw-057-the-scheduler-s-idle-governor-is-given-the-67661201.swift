import DocKit

/// DocKit conversion of `PW-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-057 — The scheduler's idle governor is given the table at the same indices (schedulerStates)…", path: "tarwin/decisions/pw/pw-057-the-scheduler-s-idle-governor-is-given-the-67661201")
enum DecisionPW057TheSchedulerSIdleGovernorIs67661201 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The scheduler's idle governor is given the table at the same indices (`schedulerStates`), so the index it selects names the firmware entry. Its model-relative power is the state's distance from the deepest one. A state the machine cannot bring the CPU back from stays in place with latencies the governor rejects.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Devicetree and `_LPI` give no power figure and `_CST`'s is not comparable across tables; both ACPI forms and the devicetree binding order states by increasing saving, which is all the governor's comparison needs. Keeping indices fixed means the governor's choice never has to be translated back.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1841, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
