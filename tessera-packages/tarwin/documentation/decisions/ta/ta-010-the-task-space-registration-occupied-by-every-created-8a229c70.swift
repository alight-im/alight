import DocKit

/// DocKit conversion of `TA-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-010 — The task-space registration occupied by every created process joins the per-process…", path: "tarwin/decisions/ta/ta-010-the-task-space-registration-occupied-by-every-created-8a229c70")
enum DecisionTA010TheTaskSpaceRegistrationOccupiedBy8A229C70 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The task-space registration occupied by every created process joins the per-process kernel-memory charge: its object header, `ProcessSlot`, `ProcessCallState` and the member-directory entry are included in `occupiedProcessMemory`. The separate `JobMember` slot remains charged by the job tree itself, while per-image thread and handle backing arrays are excluded from this fixed term because their widths are image inputs rather than constants of the task-space registration.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 counts kernel memory held on a process's behalf, and TA-008/TA-009 still left the fixed object and call-state records that every process occupies before lifecycle admission uncharged. Admission is still the latest pre-publication edge, so charging those records there is atomic to every observer while rollback and termination reverse them with the rest of the process footprint. The backing arrays need their exact per-image widths rather than a constant and are the next accounting term, not a reason to leave the fixed object registration free. Tests: `LifecycleAdmissionTests.testLifecycleRegistrationStorageIsPartOfPublishedFootprint`, `testInitialImageFootprintConsumesTheJobCeilingAtAdmission`, `testRefusedLifecycleAdmissionRollsBackTheInitialJobCharge`, `testDuplicateAdmissionKeepsTheLiveProcessCharge`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 170, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
