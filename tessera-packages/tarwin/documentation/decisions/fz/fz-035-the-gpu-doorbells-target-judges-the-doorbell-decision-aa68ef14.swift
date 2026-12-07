import DocKit

/// DocKit conversion of `FZ-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-035 — The gpu-doorbells target judges the doorbell decision path as three total functions…", path: "tarwin/decisions/fz/fz-035-the-gpu-doorbells-target-judges-the-doorbell-decision-aa68ef14")
enum DecisionFZ035TheGpuDoorbellsTargetJudgesTheAA68EF14 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `gpu-doorbells` target judges the doorbell decision path as three total functions: `DoorbellEnforcement.decide` over the eight translation-fact patterns against both backings (compared exactly, since it is a decision function, with leniency only for which of several simultaneously broken rules a refusal names — section 22.3 fixes the verdict, not the order of the checks), `DoorbellPageSet` construction over shaped offset storage (soundness judged from the offsets themselves, not from the defect the input asked for, because a defect that does not apply leaves the storage sound), and `grantDoorbell` against a reference sound page set, where the hook must be reached exactly when enforcement, epoch, process and designation all pass and then with exactly the grant's arguments. Grants run against sound reference storage whatever defect the shape carries, so the two surfaces are judged independently.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 22.3 and 34.1 (the GPU row: doorbell attributes and revocation): a doorbell mapping that is readable, cached or executable is a device-memory confusion primitive, so the interesting defect is a grant the rules forbid reaching the platform's mapping hook at all, which a crash oracle cannot see (tests `GpuDoorbellFuzzTests`; `tarwin-fuzz --target gpu-doorbells`, in `--benchmark`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2732, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
