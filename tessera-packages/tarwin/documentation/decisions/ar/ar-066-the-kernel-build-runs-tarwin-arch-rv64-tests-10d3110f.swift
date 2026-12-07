import DocKit

/// DocKit conversion of `AR-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-066 — The kernel build runs tarwin-arch-rv64/tests/check-image-general-registers.sh on the…", path: "tarwin/decisions/ar/ar-066-the-kernel-build-runs-tarwin-arch-rv64-tests-10d3110f")
enum DecisionAR066TheKernelBuildRunsTarwinArch10D3110F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel build runs `tarwin-arch-rv64/tests/check-image-general-registers.sh` on the linked rv64 image: an instruction naming an `f` or `v` register, `fcsr`, `frm`, `fflags`, `vstart`, `vxsat`, `vxrm` or `vcsr`, or a `vset*` instruction fails the build unless its function is listed in `Sources/TarwinArchRv64Asm/floating-point.symbols` (the trap entry and exit, the context switch and the floating-point save and restore), and a listed function the image defines that touches none fails too. An assembler-local label kept in the symbol table belongs to the function before it. `tests/check-kernel-profile.sh` proves both refusals on assembled fixtures. `sstatus.FS` and `sstatus.VS` are not counted: they hold no thread data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 rule 2, as AA-061 and AX-058. Compiled rv64 kernel code is built for `rv64imac`, so it cannot name such a register, but the entry assembly is assembled with F and D and the link is where both meet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2646, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
