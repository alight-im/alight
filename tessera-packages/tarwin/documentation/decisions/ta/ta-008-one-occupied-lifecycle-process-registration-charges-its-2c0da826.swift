import DocKit

/// DocKit conversion of `TA-008` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TA-008 — One occupied lifecycle process registration charges its fixed kernel storage — the…", path: "tarwin/decisions/ta/ta-008-one-occupied-lifecycle-process-registration-charges-its-2c0da826")
enum DecisionTA008OneOccupiedLifecycleProcessRegistrationCharges2C0DA826 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        One occupied lifecycle process registration charges its fixed kernel storage — the process record plus its footprint-report and teardown-completion index nodes — as part of that process's footprint. Admission charges image memory and this registration storage together before lifecycle or pressure storage admission, pressure victim selection receives the same total, and later memory or external-footprint publications always add the registration term with saturation. The charge is rolled back with the image charge when admission fails; once the process terminates, the ordinary job-member detach reverses the process footprint while the uncharged fixed slot itself remains pinned kernel capacity until recycling.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.13 counts kernel memory held on a process's behalf in the footprint its job is limited on. JT-007 made occupied job-tree registry slots exact, but lifecycle's per-process fixed records were still free kernel memory: a job could fill the lifecycle, pressure-index and death-publication tables without that storage appearing in either its ceiling or jetsam victim selection. Charging the occupied registration rather than the whole pinned slab preserves fixed-pool allocation while making object population accountable; releasing it through process footprint accounting matches the process ownership edge without requiring teardown to mutate a dead member. Tests: `LifecycleAdmissionTests.testLifecycleRegistrationStorageIsPartOfPublishedFootprint`, `testInitialImageFootprintConsumesTheJobCeilingAtAdmission`, `testRefusedLifecycleAdmissionRollsBackTheInitialJobCharge`, `testDuplicateAdmissionKeepsTheLiveProcessCharge`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 196, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
