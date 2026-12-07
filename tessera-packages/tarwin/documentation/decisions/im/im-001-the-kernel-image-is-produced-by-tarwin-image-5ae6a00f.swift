import DocKit

/// DocKit conversion of `IM-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-001 — The kernel image is produced by tarwin-image-link from a static position-independent…", path: "tarwin/decisions/im/im-001-the-kernel-image-is-produced-by-tarwin-image-5ae6a00f")
enum DecisionIM001TheKernelImageIsProducedBy5AE6A00F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel image is produced by `tarwin-image-link` from a static position-independent `ld.lld` link (`-pie`, image base zero, `kernel.ld`). The converter refuses any dynamic relocation other than the architecture's relative type with symbol zero (`R_AARCH64_RELATIVE`, `R_X86_64_RELATIVE`, `R_RISCV_RELATIVE`), SHT_REL/RELR/packed tables, slots outside file-backed `.data.rel.ro`/`.data`, unaligned or duplicate slots and targets outside the image; it stores each addend in its slot, records the slots as the RELR relative table of `.tirload` with every other table empty and the GPU scalar zero, and drops `.dynamic`, `.dynsym`, `.dynstr`, `.hash`, `.gnu.hash` and `.rela.dyn`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.5 allows no relocations other than relative relocations applied by tarboot, and §7.1 forbids PT_DYNAMIC and PT_INTERP. The link is multi-object across every tarwin package for three ISAs; refusing rather than dropping an unsupported relocation follows IMAGE-WIRE and LD-006.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2001, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
