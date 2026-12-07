import DocKit

/// DocKit conversion of `PR-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-016 — The compile service emits one canonical ELF64 ET_DYN probe image: one 4 KiB-aligned…", path: "tarwin/decisions/pr/pr-016-the-compile-service-emits-one-canonical-elf64-et-e2d9517b")
enum DecisionPR016TheCompileServiceEmitsOneCanonicalE2D9517B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The compile service emits one canonical ELF64 `ET_DYN` probe image: one 4 KiB-aligned read/execute text `PT_LOAD` whose file offset and virtual address are both 0x1000 and whose file and memory sizes are identical, exactly the null, `.text`, `.tarwin.probe` and `.shstrtab` sections in order, zero ELF processor/ABI flags, a zero ELF physical-address field, canonical zero padding and no trailing bytes. Machine-code bytes are a fully linked input with every relocation already resolved; the emitter verifies scalar layout overflow before the first output byte and only then exposes bytes to the device-key probe-role signing step. The kernel parser is the same canonical contract, not a general ELF parser: it rejects extra sections or loads, nonzero ELF processor/ABI flags or physical addresses, executable zero-fill, nonzero padding, trailing bytes and every writable load or section, including writable non-executable data, because mutable image memory would be probe state outside the declared maps.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires native compilation under the kernel code model and signing but does not define the probe object container. One emitter/parser contract removes ad hoc linker layout drift, keeps every executable byte file-backed and signed, preserves W^X and avoids dynamic-loader semantics. Section 27.2 requires probe state to live in probe maps, so writable image memory cannot be accepted as harmless non-executable data; extra unexamined ELF semantics would likewise be outside the verified probe artifact. Making machine code an input is not a stub: code generation remains the compiler's responsibility, while the security-critical container boundary is exact and testable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 347, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
