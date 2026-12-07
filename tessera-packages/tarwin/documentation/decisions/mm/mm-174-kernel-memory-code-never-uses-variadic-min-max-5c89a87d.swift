import DocKit

/// DocKit conversion of `MM-174` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-174 — Kernel memory code never uses variadic min/max or generic Sequence predicates such as…", path: "tarwin/decisions/mm/mm-174-kernel-memory-code-never-uses-variadic-min-max-5c89a87d")
enum DecisionMM174KernelMemoryCodeNeverUsesVariadic5C89A87D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel memory code never uses variadic `min`/`max` or generic Sequence predicates such as `contains(where:)`/`allSatisfy`; it writes the same bounded scalar comparisons and scans explicitly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Embedded Swift's no-allocation profile diagnoses allocation inside the witness-table implementations those conveniences require, even when a particular call never copies a sequence. Explicit scans have exactly the same bounded behavior and make the absence of hidden array storage local and auditable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1535, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
