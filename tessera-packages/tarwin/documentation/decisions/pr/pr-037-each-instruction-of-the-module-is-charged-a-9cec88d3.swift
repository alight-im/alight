import DocKit

/// DocKit conversion of `PR-037` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-037 — Each instruction of the module is charged a fixed conservative number of native…", path: "tarwin/decisions/pr/pr-037-each-instruction-of-the-module-is-charged-a-9cec88d3")
enum DecisionPR037EachInstructionOfTheModuleIs9CEC88D3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Each instruction of the module is charged a fixed conservative number of native instructions (five per operand for materialisation and spills, plus a per-kind base; 64 per function entered; 48 for a bit-manipulation or overflow intrinsic), encoded as exact terms so the existing cost algebra adds them. The bound is checked against the back end's real output for a loop-free filter on each architecture, and the runtime instruction meter stays the enforcement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 budgets native instructions, but instruction selection differs per architecture and the verifier must not depend on a back end. An over-count only rejects probes near the limit; an under-count would let the meter, not the verifier, stop a probe.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 370, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
