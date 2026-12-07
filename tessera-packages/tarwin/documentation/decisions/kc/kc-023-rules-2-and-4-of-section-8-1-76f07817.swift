import DocKit

/// DocKit conversion of `KC-023` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-023 — Rules 2 and 4 of section 8.1 are also checked on the machine code…", path: "tarwin/decisions/kc/kc-023-rules-2-and-4-of-section-8-1-76f07817")
enum DecisionKC023Rules2And4OfSection76F07817 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Rules 2 and 4 of section 8.1 are also checked on the machine code: `check-kernel-profile.sh` of kcore and of `tarwin-arch-aarch64` compiles the package as a kernel object (Embedded, `-Osize -no-allocations -Xcc -mgeneral-regs-only`), disassembles it and fails if any instruction names a `v`, `q`, `d`, `s`, `h`, `b` or `z` register, or if the object has an `.eh_frame` or `.gcc_except_table` section.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The type check on SIL cannot see what the code generator does: with every register available it zeroes and copies integer buffers through NEON registers, which would corrupt the vector state of the interrupted thread, since the kernel saves that state lazily (section 12.10). Checking the instructions is the only direct evidence that "no other kernel code can touch floating-point or vector state".
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1679, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
