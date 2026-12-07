import DocKit

/// DocKit conversion of `MM-166` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-166 — Direct-map publication validates sorted, disjoint, aligned whole architecture blocks…", path: "tarwin/decisions/mm/mm-166-direct-map-publication-validates-sorted-disjoint-aligned-79f2d054")
enum DecisionMM166DirectMapPublicationValidatesSortedDisjoint79F2D054 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Direct-map publication validates sorted, disjoint, aligned whole architecture blocks before any page-table write: 64 GiB on aarch64 and 1 GiB on x64/rv64, exactly as §13.2 names for the direct map. Every usable, firmware-runtime, ACPI, persistent, boot-set, boot-information and panic-record byte must be covered; `reserved` and `unusable` descriptors do not require coverage because they are not memory the kernel may own and reserved memory-map space may name MMIO. Empty aligned blocks may be omitted, but a supplied block that contributes no required byte is rejected. Validation is a one-pass boot input check.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.14 requires a non-executable direct map of physical memory, while Appendix A.1 does not classify which memory-map kinds are kernel-owned memory or prescribe block composition. Covering all descriptors would risk cacheable aliases of MMIO holes; covering only currently usable memory would omit boot, panic, firmware-runtime and later-reclaimable RAM the kernel legitimately addresses. Whole-block validation matches the large-page table and makes incomplete or speculative extra coverage fail closed before publication.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1255, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
