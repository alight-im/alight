import DocKit

/// DocKit conversion of `TA-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-007 — Lifecycle admission charges a newly created process's already-resident image footprint…", path: "tarwin/decisions/ta/ta-007-lifecycle-admission-charges-a-newly-created-process-s-e9f60ac9")
enum DecisionTA007LifecycleAdmissionChargesANewlyCreatedE9F60AC9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle admission charges a newly created process's already-resident image footprint to its job before fixed lifecycle or pressure storage admission is attempted. A ceiling refusal is `jobMemoryLimit`; if the later storage admission refuses, the charge is shrunk back to zero before the caller receives failure; a duplicate is recognized before any resize and leaves the live record's charge untouched.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 counts a process's memory from creation, not from the first asynchronous footprint report. Charging only on that report left a window in which image memory was neither under the job ceiling nor enforceable; charging only after lifecycle storage admission made rollback depend on the caller. The admission edge is before handle or thread escape, so charging there is atomic for every observer while failure still leaves the unpublished process with exact zeroed accounting. Tests: `LifecycleAdmissionTests.testInitialImageFootprintConsumesTheJobCeilingAtAdmission`, `testRefusedLifecycleAdmissionRollsBackTheInitialJobCharge`, `testDuplicateAdmissionKeepsTheLiveProcessCharge`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 200, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
