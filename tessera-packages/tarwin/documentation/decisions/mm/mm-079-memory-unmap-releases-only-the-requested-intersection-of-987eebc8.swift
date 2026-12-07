import DocKit

/// DocKit conversion of `MM-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-079 — Memory.unmap releases only the requested intersection of each reservation, splitting or…", path: "tarwin/decisions/mm/mm-079-memory-unmap-releases-only-the-requested-intersection-of-987eebc8")
enum DecisionMM079MemoryUnmapReleasesOnlyTheRequested987EEBC8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.unmap` releases only the requested intersection of each reservation, splitting or trimming the reservation as needed even where mappings cover it. It accounts every intersecting mapping independently of reserved gaps, and preflights mapping and reservation split capacity before changing either.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.3 makes unmap range-based and releases reserved ranges. Releasing untouched reservation pages or skipping mapped bytes behind an unmapped reservation gap would break both fixed-map authority and backing lifetime; an unsuccessful split must leave the entire address-space state unchanged.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 799, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
