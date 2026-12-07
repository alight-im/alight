import DocKit

/// DocKit conversion of `AA-013` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-013 — An aarch64 per-CPU exception stack is validated as exactly two contiguous 16 KiB…", path: "tarwin/decisions/aa/aa-013-an-aarch64-per-cpu-exception-stack-is-validated-bcd89bc8")
enum DecisionAA013AnAarch64PerCpuExceptionStackBCD89BC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An aarch64 per-CPU exception stack is validated as exactly two contiguous 16 KiB writable data pages with an unmapped guard page immediately below, while its TPIDR_EL1 control block is any aligned pinned range of at least the three assembly-owned words whose touched pages are private writable kernel memory at the corresponding contiguous physical bytes. Control initialization writes stack top, zero nesting and zero user-GCS publication before vector installation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 requires per-CPU exception/interrupt stacks of the same 32 KiB size but does not define their control-block topology. The entry assembly needs three words at fixed TPIDR_EL1 offsets; proving page-level ownership without requiring the rest of the per-CPU allocation to be contiguous with the stack preserves the architecture-independent per-CPU layout while closing guard, overlap and partially mapped-control failure modes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1472, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
