import DocKit

/// DocKit conversion of `OB-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-041 — A system power state change is traced with domain zero, the state left as the previous…", path: "tarwin/decisions/ob/ob-041-a-system-power-state-change-is-traced-with-e8da442c")
enum DecisionOB041ASystemPowerStateChangeIsE8DA442C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A system power state change is traced with domain zero, the state left as the previous word, and a next word holding the state entered in bits 0 to 7, the connected-standby phase in bits 8 to 15 and the cause in bits 16 to 23 (`PowerTraceWords`, which also reads the words back).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-032 gives a power record a previous and a next word; `PowerStateEvent` (tarwin-power) also carries a phase and a cause, which section 26.1's standby maintenance wake-ups need in order to be told apart. Both fit the next word without changing the record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 431, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
