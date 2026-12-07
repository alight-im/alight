import DocKit

/// DocKit conversion of `AA-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-001 — aarch64 machine contexts are 640 bytes: callee-owned x19...x30, kernel SP, FPCR/FPSR…", path: "tarwin/decisions/aa/aa-001-aarch64-machine-contexts-are-640-bytes-callee-owned-3914c67a")
enum DecisionAA001Aarch64MachineContextsAre640Bytes3914C67A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 machine contexts are 640 bytes: callee-owned x19...x30, kernel SP, FPCR/FPSR, the current or initial GCSPR_EL2 word at offset 120, and q0...q31. Trap-frame allocation is 848 bytes: 832 bytes of architectural state (including user GCSPR_EL0 at offset 304) plus the vector-slot kind at offset 832. Per-CPU exception control uses TPIDR_EL1 offset 0 for the exception-stack top, offset 8 for the entry-owned nesting count and offset 16 for the machine-wide user-GCS publication gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 8.3, 11.3 and 18.4 require complete eager ordinary vector state, per-CPU exception stacks and exact context restoration but do not define an architectural serialization. One fixed layout shared by assembly and Swift prevents drift; keeping the nesting count in entry-owned per-CPU storage lets dispatchers unmask interrupts without corrupting nested frames; the vector stub masks DAIF before touching that count so the count publication-to-stack-switch window is closed.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1179, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
