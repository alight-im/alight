import DocKit

/// DocKit conversion of `IM-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-050 — x64's processor inventory is read at the memory stage from the firmware's static ACPI…", path: "tarwin/decisions/im/im-050-x64-s-processor-inventory-is-read-at-the-31216125")
enum DecisionIM050X64SProcessorInventoryIsRead31216125 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64's processor inventory is read at the memory stage from the firmware's static ACPI tables: the RSDP the boot information block carries names the root description table (the extended XSDT at revision 2 or later, the ACPI 1.0 RSDT otherwise), whose entries are walked to the multiple-APIC table. Every step validates before it reads — the descriptor's signature, alignment and both checksums, the directory's own header and checksum, and the child's — and a table reached through evidence that does not validate is absent, never guessed at. The walking glue is `TarwinKernelFirmware`, a nested package of the kernel composition (`tessera/build/tarwin-kernel/firmware/`), kernel-linkable and non-allocating, indexed by physical address through the direct map exactly as the device tree is on the other architectures; the MADT records themselves are the boot package's `madtProcessors`, already kernel-linkable, so no table format is parsed twice.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.6 hands the kernel the RSDP on x64 where the other architectures read a device tree, and section 6.7 requires the processors firmware describes. The spec does not say how the kernel reaches the table set; the checksum chain is the only integrity evidence ACPI offers, and the kernel has no signature over firmware tables. Physical indexing through the direct map matches how the composition already reads the device tree and keeps the walk free of mapping bookkeeping before the page allocator exists.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Interpreting the tables in tarboot and passing a digested inventory in the boot information block (rejected: the block's format is Appendix A's contract, and the kernel validating the same chain tarboot did keeps firmware-table trust in one place); copying tarboot's walker into the composition (rejected: tarboot's is bound to its firmware-region map, and the MADT records themselves are already kernel-linkable in the boot package).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2293, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
