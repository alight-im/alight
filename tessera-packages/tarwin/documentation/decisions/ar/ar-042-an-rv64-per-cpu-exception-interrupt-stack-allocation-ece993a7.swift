import DocKit

/// DocKit conversion of `AR-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-042 — An rv64 per-CPU exception/interrupt stack allocation is admitted as one memory topology…", path: "tarwin/decisions/ar/ar-042-an-rv64-per-cpu-exception-interrupt-stack-allocation-ece993a7")
enum DecisionAR042AnRv64PerCpuExceptionInterruptECE993A7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An rv64 per-CPU exception/interrupt stack allocation is admitted as one memory topology before `tp`/`sscratch` publication: a pinned contiguous physical control range satisfying the assembly control-block alignment, six contiguous write-back writable non-executable non-global data pages, an unmapped guard page immediately below them, and disjoint page-aligned Zicfiss shadow storage whose every leaf uses the dedicated supervisor shadow encoding. Validation covers only pages touched by the control range so adjacent bytes may belong to the wider per-CPU object; trap-vector publication and hart activation remain composition decisions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §8.3 requires interrupt and exception execution on per-CPU stacks with guard and shadow stack, while the rv64 trap path consumes a per-CPU control block before a general frame exists. Nothing in the architecture itself proves that those virtual and physical ranges have the required shape. A single validator makes the composition fail closed for missing final pages, substituted data mappings, overlapping shadow storage or a mapped guard without duplicating page-table decoding in each boot composition.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1727, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
