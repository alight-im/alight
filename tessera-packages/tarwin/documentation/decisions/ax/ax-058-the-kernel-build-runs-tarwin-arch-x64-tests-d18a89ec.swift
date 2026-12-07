import DocKit

/// DocKit conversion of `AX-058` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-058 — The kernel build runs tarwin-arch-x64/tests/check-image-general-registers.sh on the…", path: "tarwin/decisions/ax/ax-058-the-kernel-build-runs-tarwin-arch-x64-tests-d18a89ec")
enum DecisionAX058TheKernelBuildRunsTarwinArchD18A89EC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel build runs `tarwin-arch-x64/tests/check-image-general-registers.sh` on the linked x64 image, the gate AA-061 gave aarch64: an instruction naming an `xmm`, `ymm`, `zmm`, `mm`, `st`, `k` or `tmm` register, an x87 instruction, LDMXCSR or STMXCSR, or an instruction of the XSAVE, FXSAVE or AMX-configuration families fails the build unless its function is listed in `Sources/TarwinArchX64Asm/floating-point.symbols` (the entry routines that save and restore extended state), and a listed function the image defines that touches none fails too. The application-processor trampoline is 16-bit and 32-bit code, which read as 64-bit instructions is noise (its real-mode bytes decode as an x87 subtract); `Sources/TarwinArchX64Asm/legacy-mode.symbols` names those symbols with their mode, the 64-bit reading skips them and each is read again in its own mode, where nothing is exempt. An assembler-local label kept in the symbol table belongs to the function before it. `tests/check-kernel-profile.sh` proves both refusals on assembled fixtures. XGETBV and XSETBV are not counted: XCR0 holds no thread data.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 rule 2. AA-061 left x64 to the compiler flags alone; a flag dropped from the build, a package compiled another way or an assembly routine added outside the bracket would have gone unseen, and the kernel saves extended state lazily, so one SSE copy in an interrupt path corrupts the interrupted thread. The mnemonic test is needed on x64 because XSAVE and XRSTOR name no register. Skipping the trampoline without reading it in its mode would have left it unchecked.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2645, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
