import DocKit

/// DocKit conversion of `PR-009` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-009 — Verifier control flow represents hash-table and ring state operations as typed helper…", path: "tarwin/decisions/pr/pr-009-verifier-control-flow-represents-hash-table-and-ring-ce4feb0a")
enum DecisionPR009VerifierControlFlowRepresentsHashTableCE4FEB0A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Verifier control flow represents hash-table and ring state operations as typed helper terms carrying the manifest map index and operation. Target-independent map or ring helper terms are rejected; the only target-independent helper terms are verdict-producing operations. A typed helper costs the call instructions inside the probe, while the kernel helper implementation has its own fixed bound (64 collision probes for hash tables and at most one 256-byte ring record).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 requires defined semantics and helper-only access without defining how the verifier proves the helper target. An untyped helper term could pair a hash operation with a ring object (or the reverse), making acceptance depend on runtime failure rather than static verification. Pricing only the probe's own call instructions matches the section's probe worst-case instruction bound while the fixed helper bounds independently terminate every hook hit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 340, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
