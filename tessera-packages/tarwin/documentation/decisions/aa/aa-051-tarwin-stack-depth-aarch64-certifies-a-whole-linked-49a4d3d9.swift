import DocKit

/// DocKit conversion of `AA-051` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-051 — tarwin-stack-depth-aarch64 certifies a whole linked kernel image without per-function…", path: "tarwin/decisions/aa/aa-051-tarwin-stack-depth-aarch64-certifies-a-whole-linked-49a4d3d9")
enum DecisionAA051TarwinStackDepthAarch64CertifiesA49A4D3D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        `tarwin-stack-depth-aarch64` certifies a whole linked kernel image without per-function exemptions for two things the linker and compiler produce. (1) Several symbols at one address name one function: the function-typed symbol names it and the others are aliases, and an annotation may use any of them (the kernel entry is both `tarwin_aarch64_kernel_entry` and the link's `__tarwin_image_code_start`). (2) A compiler jump table is proven from the image instead of being stated with `jumps`: the `br` is accepted only when a `cmp` with an immediate and a `b.hi`/`b.hs` directly bound the index register (a 32-bit compare only when the instruction before it wrote the 32-bit register, or the load extends the index with `uxtw`), nothing but address formation, the table load, the target add, `nop` and constant moves lies between the branch and the `br`, no direct branch of the image lands in that run, the table lies in a `PROGBITS` section that is allocated and not writable, and every computed target is an instruction of the same function outside any other proven table's run. Anything else stays an indirect jump and needs `jumps`. Spec §8.3 asks for the depth "from the call graph"; a jump proven to stay in its function adds no edge.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2376, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
