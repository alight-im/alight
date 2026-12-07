import DocKit

/// DocKit conversion of `TA-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-011 — Lifecycle footprint accounting carries the exact per-image thread-slot and handle-cell…", path: "tarwin/decisions/ta/ta-011-lifecycle-footprint-accounting-carries-the-exact-per-image-02677eb7")
enum DecisionTA011LifecycleFootprintAccountingCarriesTheExact02677EB7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lifecycle footprint accounting carries the exact per-image thread-slot and handle-cell backing term from `ProcessKey.fixedFootprint` in addition to `occupiedProcessMemory`. Initial admission charges image memory, fixed registration memory and backing together; every later memory or external-footprint publication retains the same backing term for both pressure victim selection and job accounting. If lifecycle admission fails after job charging, rollback returns the member only to the backing charge that still exists, not zero; task-space teardown's detach is the sole edge that releases that immutable backing.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TA-010 identified the backing arrays as the remaining per-image accounting term. §13.13 counts this preallocated kernel memory from process creation whether or not individual slots are occupied, so excluding it made both ceiling enforcement and jetsam victim selection too small by an image-dependent amount. Rolling back to zero would erase memory the unpublished process still occupies; rolling back only the image and lifecycle-registration terms preserves exact ownership until teardown. Tests: `LifecycleAdmissionTests.testLifecycleRegistrationStorageIsPartOfPublishedFootprint`, `testInitialImageFootprintConsumesTheJobCeilingAtAdmission`, `testRefusedLifecycleAdmissionRollsBackTheInitialJobCharge`, `testDuplicateAdmissionKeepsTheLiveProcessCharge`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 162, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
