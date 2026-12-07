import DocKit

/// DocKit conversion of `AX-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-030 — The x64 feature snapshot keeps the existing 36-word stage-0 layout unchanged: CPUID…", path: "tarwin/decisions/ax/ax-030-the-x64-feature-snapshot-keeps-the-existing-36-783ceb7b")
enum DecisionAX030TheX64FeatureSnapshotKeepsThe783CEB7B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The x64 feature snapshot keeps the existing 36-word stage-0 layout unchanged: CPUID leaves 0, 80000000, 1, 7:0, 80000001, 80000007, D:0 and 8000000A in words 0...31, VMX capability MSRs in words 32...33 and zero in words 34...35. AMD IBPB evidence may be supplied only by optional extension words 36...39 containing CPUID.80000008; leaf-8000000A EBX is never reinterpreted as that evidence. AMX admission is a separate exact CPUID fact set: AMX-TILE, XFD in leaf D:1, and both XCR0 tile components in leaf D:0; AMX-BF16 and AMX-INT8 remain independent instruction-subset evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The prior decode reused word 29 for AMD IBPB even though the fixed snapshot makes that word part of the SVM capabilities leaf, so ASID inventory could masquerade as a branch-prediction barrier. Extending after the reserved zero words preserves the boot boundary without requiring existing producers to change. AMX state control has different requirements from AMX instruction availability: XFD and both XCR0 tile components are required for Tarwin's lazy-state mechanism, while arithmetic subsets do not change the machine state being preserved, so the evidence remains decomposed rather than collapsed into a vendor feature flag.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1541, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
