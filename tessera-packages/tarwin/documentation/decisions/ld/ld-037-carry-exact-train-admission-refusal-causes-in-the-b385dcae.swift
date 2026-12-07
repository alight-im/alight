import DocKit

/// DocKit conversion of `LD-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-037 — Carry exact train-admission refusal causes in the note-4 result: expiry produces the…", path: "tarwin/decisions/ld/ld-037-carry-exact-train-admission-refusal-causes-in-the-b385dcae")
enum DecisionLD037CarryExactTrainAdmissionRefusalCausesB385DCAE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Carry exact train-admission refusal causes in the note-4 result: expiry produces the `TIR-RT-0400` delivery-unit-expired cause, a build train newer than the device or a kernel TIR version different from the current train produces the `TIR-RT-0402` built-for-another-train cause, and malformed or nonconforming note evidence remains a generic invalid result because TIR assigns no runtime cause to it. The Boolean admission wrapper is preserved for structural composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 requires the loader to check expiry and train using `TIR-RT-0400` and `TIR-RT-0402`. A Boolean result forces callers to lose those mandated causes or guess them later from mutable inputs; carrying them at the admission boundary is the loader-local evidence surface. Signature failure `TIR-RT-0401` belongs to the separate cryptographic validation boundary and is not fabricated here.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1017, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
