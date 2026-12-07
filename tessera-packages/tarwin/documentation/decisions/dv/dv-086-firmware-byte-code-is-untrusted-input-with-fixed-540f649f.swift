import DocKit

/// DocKit conversion of `DV-086` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-086 — Firmware byte code is untrusted input with fixed bounds (AcpiLimits): namespace nodes…", path: "tarwin/decisions/dv/dv-086-firmware-byte-code-is-untrusted-input-with-fixed-540f649f")
enum DecisionDV086FirmwareByteCodeIsUntrustedInput540F649F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Firmware byte code is untrusted input with fixed bounds (`AcpiLimits`): namespace nodes, bytes of one Buffer or String and elements of one Package, bytes of one table, opcodes executed by one top-level evaluation or table load, and method nesting depth; exceeding one fails that evaluation with a distinct error. A table is loaded whole or not at all: checksum, signature and length are verified first and any failure removes every node the load created. Objects a method creates are removed when it returns or fails, in creation order reversed, and a node identity carries a generation so an identity taken before removal never names a later object in the same slot. Writes a failed load or method already made to objects that existed before it, and to hardware, are not undone. SystemMemory, SystemIO, PCI_Config, EmbeddedControl, CMOS and PciBarTarget accesses go only through the host, which must admit SystemMemory only inside the boot memory map's firmware-reserved, ACPI NVS and device ranges (`AcpiMemoryFence`, a binary search over disjoint ranges) and never ordinary RAM; a refused access fails the evaluation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §19.1 is silent on malformed or hostile firmware code, but §1.4 and the kernel's fail-closed rule require that no input can hang or corrupt the kernel. AML has unbounded loops, recursion and allocation, so each needs an explicit budget; the defaults admit real firmware (the largest production DSDTs are a few megabytes and tens of thousands of nodes) with headroom. Transactional loading prevents a half-described machine from being enumerated. Hardware and pre-existing object writes cannot be rolled back because AML side effects are real register writes; saying so is more honest than pretending atomicity. The memory fence exists because an OperationRegion address is a number chosen by firmware code: without it AML would be an arbitrary kernel-memory read/write primitive.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2357, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
