import DocKit

/// DocKit conversion of `VM-035` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-035 — An x64 direct boot enters through an environment tvmm composes into one machine-owned…", path: "tarwin/decisions/vm/vm-035-an-x64-direct-boot-enters-through-an-environment-06748206")
enum DecisionVM035AnX64DirectBootEntersThrough06748206 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 direct boot enters through an environment tvmm composes into one machine-owned, page-aligned guest extent (`entryTables`), reserved in the memory map: page 0 is a three-entry descriptor table (null, 64-bit code at selector 0x08, data at 0x10), page 1 the root of four-level tables, later pages the lower tables in ascending address order. The identity map is exact: only the kernel, device-tree, boot-set, handoff and table extents translate, writable and supervisor-only, with a 2 MiB page only where an aligned 2 MiB block lies wholly inside one extent and 4 KiB pages at the edges. The boot vCPU's register set 3 is CR0 = PG, WP, NE, ET, MP, PE; CR4 = PAE; EFER = LME, LMA; flat cached segments matching the table; a busy 64-bit task segment with selector zero; and an empty interrupt table. The native backend sets the system state before the integer bank and program state. Other architectures are refused an entry-table extent, and x64 is refused without one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 requires long mode with an identity map of the loaded images and the boot information block but names no table layout, page size, segment contents or owner, and a direct boot has no firmware to supply them. Rounding extents out to large pages would map guest-physical holes and unrelated RAM, hiding stray kernel accesses that the specified map makes fault. NXE, global pages and five-level paging are left to the kernel, which replaces these tables; enabling them here would add state the kernel's own entry code must then agree with. The system state is the only part of the entry the kernel validates on content, so setting it first means a refusal leaves the integer bank and entry address untouched.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1900, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
