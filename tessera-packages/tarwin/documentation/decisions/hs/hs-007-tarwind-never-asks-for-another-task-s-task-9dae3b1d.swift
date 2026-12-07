import DocKit

/// DocKit conversion of `HS-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-007 — tarwind never asks for another task's task port.", path: "tarwin/decisions/hs/hs-007-tarwind-never-asks-for-another-task-s-task-9dae3b1d")
enum DecisionHS007TarwindNeverAsksForAnotherTask9DAE3B1D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwind` never asks for another task's task port. The task host maps, protects, unmaps and starts threads in its own task on `tarwind`'s instruction, over the task's command port. `tarwind` trusts nothing the task host reports.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 555, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
