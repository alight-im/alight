import DocKit

/// DocKit conversion of `AX-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-046 — tarwin-arch-x64 is held to the section 8.1 kernel profile the way tarwin-arch-aarch64…", path: "tarwin/decisions/ax/ax-046-tarwin-arch-x64-is-held-to-the-section-a0281a49")
enum DecisionAX046TarwinArchX64IsHeldToA0281A49 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-arch-x64` is held to the section 8.1 kernel profile the way `tarwin-arch-aarch64` is (decision AR-044): every function is `@AnyContext`, each `Entry.S` routine's context is stated on its Swift `@_extern(c)` declaration, the package is compiled with strict memory safety, and the three types that keep an unsafe buffer (`X64TrapFrame` and the private page-table roots of `UserTranslation.swift` and `VtdTables.swift`) are `@safe` with `@unsafe` initializers. `tests/check-kernel-profile.sh` runs `tarwin-kernel-check` on the package's SIL for `x86_64-unknown-none-elf` together with kcore's, then compiles both as kernel objects with `-Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone -Xcc -fcf-protection=full` and fails if an instruction names an x87, MMX, SSE, AVX or mask register or stores below `%rsp`, if the object has unwind tables, or if an externally visible function does not begin with `endbr64`. The decoders of the wakeup mailbox and the secondary trampoline read with `loadUnaligned`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.1 applies to every kernel package and the x64 layer runs under interrupt entry, the context switch and locks, so nothing in it may block. The spec names no x64 compiler options; the stage-0 kernel build already uses the SSE, MMX and red-zone ones, and without them the compiler copies through XMM registers and keeps locals below the stack pointer, where an interrupt frame on the same stack overwrites them. Section 25.2 enables CET indirect-branch tracking in supervisor mode, so a Swift function reached through a pointer must begin with `endbr64`, which Swift emits only under `-fcf-protection`; the shadow stack needs no instruction in the function. The two decoders checked a length but no alignment, so an aligned load could trap on a buffer the caller was allowed to pass.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2164, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
