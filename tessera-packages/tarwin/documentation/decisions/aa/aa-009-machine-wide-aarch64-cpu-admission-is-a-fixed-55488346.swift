import DocKit

/// DocKit conversion of `AA-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-009 — Machine-wide aarch64 CPU admission is a fixed-storage fold over every online CPU…", path: "tarwin/decisions/aa/aa-009-machine-wide-aarch64-cpu-admission-is-a-fixed-55488346")
enum DecisionAA009MachineWideAarch64CpuAdmissionIs55488346 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Machine-wide aarch64 CPU admission is a fixed-storage fold over every online CPU: mandatory features and CPU random-number generation use logical conjunction, optional feature bits use intersection, ASID and physical-address widths use minima, and the RAS version is reported only when uniform. An empty CPU set, a reserved ASID-width encoding or an unrecognized physical-address width is unsupported.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 says unsupported mandatory hardware exists on no supported system and features count only when every core has them, but does not define the cross-core representation. Intersection/minima are the only values safe to program identically on every core, while treating a reserved width as its smallest architectural value could publish translations or entropy instructions the implementation does not actually support.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1466, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
