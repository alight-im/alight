import DocKit

/// DocKit conversion of `AA-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-032 — The architecture exposes standalone ordinary floating-point/vector save and restore…", path: "tarwin/decisions/aa/aa-032-the-architecture-exposes-standalone-ordinary-floating-86e17a6c")
enum DecisionAA032TheArchitectureExposesStandaloneOrdinaryFloating86E17A6C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The architecture exposes standalone ordinary floating-point/vector save and restore primitives for the scheduler's `@KernelFloatingPoint` bracket. Their fixed storage is independent of both machine contexts and user trap frames: q0…q31 in order at offsets 0…496, FPCR at 512 and FPSR at 520, total 528 bytes with 16-byte alignment. The primitives perform exact copies only; nesting ownership, interrupt exclusion, lane identity and the obligation to restore before returning toward user execution remain scheduler composition invariants.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 requires a lazy architecture/scheduler bracket around kernel floating-point use but does not define the state-copy boundary. Reusing the thread switch frame would couple bracket nesting to scheduling and invite aliasing; a small fixed layout is sufficient because ordinary FP/SIMD state is architectural and non-scalable. Keeping policy out of assembly preserves the layer-0 boundary while making every copied register explicit and testable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1492, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
