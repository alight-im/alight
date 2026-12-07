import DocKit

/// DocKit conversion of `BO-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-015 — For a raw SoC payload, compose the Appendix A.1 memory inventory only after validating…", path: "tarwin/decisions/bo/bo-015-for-a-raw-soc-payload-compose-the-appendix-f0eb79b3")
enum DecisionBO015ForARawSocPayloadComposeF0EB79B3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        For a raw SoC payload, compose the Appendix A.1 memory inventory only after validating the complete device tree. Memory-bank edges round inward to the platform page size and device-tree/memreserve reservations round outward; partial edge bytes are omitted rather than released. The supplied device tree must use the flattened format's required 8-byte physical alignment; the tree, whole pinned boot-set pages and TBIB pages must be pairwise disjoint and contained in usable memory, and are carved as reserved, boot-set and boot-information descriptors respectively.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §§6.2 and 6.6 require the raw-payload chain to supply a device tree and memory map but do not define how unaligned device-tree memory evidence becomes page-owned memory-map entries. Conservative inward/outward rounding preserves every reservation without releasing fractional pages, while containment and disjointness checks prevent ambiguous ownership before the kernel receives TBIB.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 277, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
