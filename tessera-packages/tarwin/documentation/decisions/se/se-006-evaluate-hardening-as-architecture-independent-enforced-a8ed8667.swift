import DocKit

/// DocKit conversion of `SE-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-006 — Evaluate hardening as architecture-independent enforced outcomes, require the complete…", path: "tarwin/decisions/se/se-006-evaluate-hardening-as-architecture-independent-enforced-a8ed8667")
enum DecisionSE006EvaluateHardeningAsArchitectureIndependentEnforcedA8ED8667 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Evaluate hardening as architecture-independent enforced outcomes, require the complete outcome set independently on every CPU before user code runs, include AArch64 MTE whenever the hardware is present, and offer no process exception. If closing the gated writer's writable alias fails, keep interrupts masked and the writer busy as a fatal CPU state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.2 names mechanism families while the architecture packages own their control bits; outcome evidence is the narrowest portable boundary. Section 25.1 permits no mixed-security SMP state or per-process weakening, and restoring interrupts or accepting more writes beside a potentially open protected alias would continue execution after the security invariant had already been lost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 504, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
