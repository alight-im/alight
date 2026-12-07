import DocKit

/// DocKit conversion of `BO-099` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-099 — Kernel boot-handoff validation requires every nonzero firmware-table root to carry the…", path: "tarwin/decisions/bo/bo-099-kernel-boot-handoff-validation-requires-every-nonzero-4a5330b7")
enum DecisionBO099KernelBootHandoffValidationRequiresEvery4A5330B7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel boot-handoff validation requires every nonzero firmware-table root to carry the alignment and representable structural prefix of the format it names: the ACPI 6.4 RSDP is 16-byte aligned and backed for 36 bytes, a flattened device tree is 8-byte aligned and backed for its 40-byte header, and the fixed 64-bit UEFI system table is 8-byte aligned and backed for 120 bytes. Backing must come from readable memory not owned for another handoff purpose — reserved, firmware-runtime data, ACPI reclaimable or NVS, or persistent memory — may be split at adjacent memory-map boundaries, and must never overlap usable memory. A table root in unusable memory, firmware-runtime code, boot-set, boot-information or panic-record memory, a hole, or too close to the end of its backing is `uncoveredFirmwareTable`; overlap with usable memory remains `firmwareTableInUsableMemory`. The full device-tree length, ACPI table chain and UEFI table contents remain separate format-validation proofs because the handoff must not dereference the physical addresses it is validating.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 5.2 and 6.6 make these tables the kernel's firmware evidence but Appendix A.1 carries only base addresses. Point-in-nonusable-memory validation accepted a root whose bytes ran into a hole or the allocator, and accepted memory the map explicitly called unusable or assigned to another object. The fixed prefixes are the most the structural handoff proof can require without trusting table contents; failing closed here keeps later firmware parsers out of ambiguously owned memory while leaving their own checksums, lengths and format rules to them. Tests: `firmwareTableIdentityAndAlignmentAreStructural`, `firmwareTablesNeedReadableUnownedBackingForTheirStructuralPrefix` and the large-map single-pass coverage test in `TarwinBootOptsTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3058, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
