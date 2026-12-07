import DocKit

/// DocKit conversion of `AX-039` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-039 — An x64 per-CPU exception/interrupt stack allocation is admitted as one memory topology…", path: "tarwin/decisions/ax/ax-039-an-x64-per-cpu-exception-interrupt-stack-allocation-a963b0cc")
enum DecisionAX039AnX64PerCpuExceptionInterruptA963B0CC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 per-CPU exception/interrupt stack allocation is admitted as one memory topology before CPU publication: a pinned contiguous physical control range satisfying the assembly control-block alignment, six contiguous write-back writable non-executable non-global data pages, an unmapped guard page immediately below them, and disjoint page-aligned supervisor CET shadow storage whose every leaf uses the dedicated shadow encoding. Validation covers only pages touched by the control range so adjacent bytes may belong to the wider architecture-independent per-CPU object; CPU publication, syscall-stack ownership, IST/ISST policy and interrupt-controller installation remain composition decisions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §8.3 requires interrupt and exception execution on per-CPU stacks with a guard and shadow stack, but does not define how composition proves that requirement before publishing GS base. Validating leaf shape and contiguity in one object removes the failure mode in which ordinary writable memory or a missing final page is mistaken for the trap stack. The validator deliberately does not install the ISST because Intel's busy-token and nesting semantics are interrupt-routing policy rather than memory topology.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1725, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
