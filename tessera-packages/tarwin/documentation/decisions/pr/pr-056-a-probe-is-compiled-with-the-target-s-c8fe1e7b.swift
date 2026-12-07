import DocKit

/// DocKit conversion of `PR-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-056 — A probe is compiled with the target's forward-edge hardening emitted, not asserted: the…", path: "tarwin/decisions/pr/pr-056-a-probe-is-compiled-with-the-target-s-c8fe1e7b")
enum DecisionPR056AProbeIsCompiledWithTheC8FE1E7B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A probe is compiled with the target's forward-edge hardening emitted, not asserted: the same flags the kernel image's own compile uses (BTI on aarch64, `-fcf-protection=branch` with Zicfilp on rv64 and IBT on x64), jump tables suppressed so no indirect jump has targets an audit cannot enumerate, and a trap after a call that does not return. The linker then proves the hardening from the machine code: every function symbol an indirect control transfer inside the sealed image can name — every global or weak function, the entry the kernel transfers into above all, and every function a non-control-flow relocation materializes the address of — must begin with the architecture's landing pad (endbr64, `bti c`/`paciasp`/`pacibsp`, or Zicfilp `lpad` with label zero) or the link ends in `.hardening`, whatever the compile flags or the manifest say. A local function every reference to which is a direct call or jump, such as the compiler's merged duplicates, can never be an indirect target inside the image, so it is not required padded: direct branches need no pad under IBT, BTI or Zicfilp. On rv64 the pad needs only even alignment, because the compressed-instruction code model aligns every instruction to two bytes; the kernel's entry validation is the same. R_RISCV_ALIGN relocations are ignored: nothing in the linker relaxes, so the padding the assembler emitted is already exact.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 rule 1 requires compilation under the kernel profile's code model and hardening. Before this decision the flags named no forward-edge protection at all, so the manifest's mandatory hardening word declared outcomes the machine code did not implement. Proving the pads in the linked text rather than trusting flag names is the spec's evidence rule applied to hardening: a flag can be renamed, dropped or ineffective without the proof noticing, the bytes cannot.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 389, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
