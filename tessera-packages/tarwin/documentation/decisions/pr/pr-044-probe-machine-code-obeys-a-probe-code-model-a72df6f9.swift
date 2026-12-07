import DocKit

/// DocKit conversion of `PR-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-044 — Probe machine code obeys a probe code model: it never uses the stack red zone and never…", path: "tarwin/decisions/pr/pr-044-probe-machine-code-obeys-a-probe-code-model-a72df6f9")
enum DecisionPR044ProbeMachineCodeObeysAProbeA72DF6F9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Probe machine code obeys a probe code model: it never uses the stack red zone and never touches a floating-point or vector register. The compile service passes the flags that make the Swift compiler obey it (x64 `-mno-red-zone -mno-sse -mno-mmx`; AArch64 `-mgeneral-regs-only`; RV64 needs none, its freestanding target has no F, D or V), and the verifier front end refuses (`codeModel`) every function the entry reaches whose attribute group in the module does not state it: `noredzone` with SSE, SSE2, MMX and AVX disabled on x64, `-fp-armv8,-neon` on AArch64, F, D and V disabled on RV64, and no feature enabled that implies them. Floating-point instructions are refused as unsupported whatever the attributes say, which also keeps x87 (which the Swift compiler's own headers do not let the service disable) out of an image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.2 lets a probe run in interrupt context on the stack of whatever it interrupted, and the kernel saves no floating-point or vector state around a hit. An interrupt or trap taken while a probe runs pushes its frame at the stack pointer, so a red zone would be overwritten; a vector register written by a probe would corrupt the interrupted thread's lazily saved state. The module's attributes are what the back end is told, so checking them ties the verified module to the code model without disassembling the object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 377, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
