import DocKit

/// DocKit conversion of `AA-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-061 — The linked aarch64 kernel is compiled with -mgeneral-regs-only and the x64 kernel with…", path: "tarwin/decisions/aa/aa-061-the-linked-aarch64-kernel-is-compiled-with-mgeneral-9e923f29")
enum DecisionAA061TheLinkedAarch64KernelIsCompiled9E923F29 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The linked aarch64 kernel is compiled with `-mgeneral-regs-only` and the x64 kernel with `-mno-sse -mno-sse2 -mno-mmx -mno-red-zone` (`tessera/build/tarwin-kernel/build-kernel.sh`), the flags the arch packages' own profile checks already used. On aarch64 the build then runs `tarwin-arch-aarch64/tests/check-image-general-registers.sh` on the link: an instruction naming a `v`, `q`, `d`, `s`, `h`, `b`, `z`, `p`, `za` or `zt` register, FPCR or FPSR fails the build unless its function is listed in `Sources/TarwinArchAarch64Asm/floating-point.symbols` (the entry routines that save, restore or clear that state), and a listed function the image defines that names none fails too. `tests/check-kernel-profile.sh` proves both refusals on assembled fixtures. Vector-length and streaming-mode control registers (ZCR, SMCR, SVCR) are not counted: they hold no thread data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 rule 2 says everything outside `@KernelFloatingPoint` is compiled for general-purpose registers only. The per-package object check (KC-023) compiled that way but the composed kernel did not, so in the image the compiler was free to zero and copy through NEON registers in any context, which would corrupt the interrupted thread's vector state because the kernel saves it lazily. A check of the link also covers the compiler's outlined helpers and every package, including ones with no object check of their own. The x64 image has no equivalent gate yet; the flags alone hold it, and a scan of the link built with them found such registers only in the x64 entry assembly.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2627, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
