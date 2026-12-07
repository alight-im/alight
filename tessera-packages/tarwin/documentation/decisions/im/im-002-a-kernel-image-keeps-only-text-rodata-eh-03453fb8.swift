import DocKit

/// DocKit conversion of `IM-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-002 — A kernel image keeps only .text*, .rodata, .eh_frame_hdr, .eh_frame, .tirtrap…", path: "tarwin/decisions/im/im-002-a-kernel-image-keeps-only-text-rodata-eh-03453fb8")
enum DecisionIM002AKernelImageKeepsOnlyText03453FB8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A kernel image keeps only `.text*`, `.rodata`, `.eh_frame_hdr`, `.eh_frame`, `.tirtrap`, `.data.rel.ro`, `.data` and `.bss`; any other allocated section (including TLS sections) fails the link. Segments are one PT_LOAD per protection class in the order R-X, R, RW (relocated, also covered by PT_GNU_RELRO), RW (data and zero-fill), each starting on a target page with file offset equal to image RVA. The first page holds only ELF and program headers and is not part of any segment.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.1 item 2 and §13.14: code is never writable, nothing writable executes, relocated read-only data is sealed. The kernel has per-CPU areas instead of a TLS template. An unmapped first page keeps RVA zero from ever being a valid kernel address.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2002, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
