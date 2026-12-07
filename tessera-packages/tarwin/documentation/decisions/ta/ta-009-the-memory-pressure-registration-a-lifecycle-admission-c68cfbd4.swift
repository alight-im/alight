import DocKit

/// DocKit conversion of `TA-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-009 — The memory-pressure registration a lifecycle admission occupies joins the same…", path: "tarwin/decisions/ta/ta-009-the-memory-pressure-registration-a-lifecycle-admission-c68cfbd4")
enum DecisionTA009TheMemoryPressureRegistrationALifecycleC68CFBD4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory-pressure registration a lifecycle admission occupies joins the same per-process kernel-memory charge: one `PressureProcessRecord` plus the victim-index capacity reserved for that process's possible membership. `occupiedProcessMemory` is therefore the lifecycle record, its two address-index nodes, the pressure record and one victim slot; victim capacity is charged even while the process is ineligible because a later band narrowing can make it eligible and the index exists with one slot per pressure record precisely so that transition cannot exhaust membership storage. The charge is still admitted, rolled back, published to pressure victim selection and reversed through the ordinary process-footprint edge exactly as the lifecycle half is.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 counts kernel memory held on a process's behalf, and TA-008 left the downstream fixed pressure registration uncounted even though every admitted process occupies it before publication. The victim slot is capacity reservation rather than active-membership accounting: pressure is constructed with one per process record, so admitting a process reserves the storage needed for any later band transition; charging only active membership would both understate the reserved kernel memory and require the pressure thread's index maintenance to mutate job accounting. Tests: `LifecycleAdmissionTests.testLifecycleRegistrationStorageIsPartOfPublishedFootprint`, `testInitialImageFootprintConsumesTheJobCeilingAtAdmission`, `testRefusedLifecycleAdmissionRollsBackTheInitialJobCharge`, `testDuplicateAdmissionKeepsTheLiveProcessCharge`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 189, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
