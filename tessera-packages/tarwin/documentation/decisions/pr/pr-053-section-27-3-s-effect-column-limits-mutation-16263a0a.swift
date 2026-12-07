import DocKit

/// DocKit conversion of `PR-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-053 — Section 27.3's effect column limits mutation, not read-only inspection.", path: "tarwin/decisions/pr/pr-053-section-27-3-s-effect-column-limits-mutation-16263a0a")
enum DecisionPR053Section273SEffectColumn16263A0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 27.3's effect column limits mutation, not read-only inspection. Packet and endpoint filters may read their declared array, per-CPU and hash maps, because such a read changes no kernel or map state; they may not store to a map or emit to a ring. The verifier distinguishes `mapRead` from mutating `mapAccess`, and the runtime helpers enforce the same boundary operation by operation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The table gives filters only a verdict as their allowed effect, while section 27.2 says probe state lives in maps and the closing rule forbids changing kernel state other than maps, rings and verdicts. Reading a lookup table is how a filter uses configuration without an effect on that table; forbidding it would make declared filter maps useless. Keeping mutation fail-closed preserves the table's verdict-only effect.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 386, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
