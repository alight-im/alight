import DocKit

/// DocKit conversion of `MM-191` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-191 — Placement without an address (§13.9, TW-034).", path: "tarwin/decisions/mm/mm-191-placement-without-an-address-13-9-tw-034-9b683a89")
enum DecisionMM191PlacementWithoutAnAddress1399B683A89 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Placement without an address (§13.9, TW-034). `Memory.map` without `Fixed` and `Memory.reserve` with `hint` 0 are placed by the kernel: `MemoryCallContext.drawPlacementEntropy` returns 64 bits of the kernel's generator, the call reduces them to the 30 bits of stacks and heap spans (`randomSlide`), and the mapping takes the first gap at or above `ordinaryMappingRegionBase` plus that many pages; with guards the lower guard starts at the drawn point, and a reservation is aligned up from it. When nothing is free from the drawn point to the end of the region the first gap of the region is taken. A drawn placement never leaves the region (`firstFit` takes a `ceiling`); only a caller's own `hint` can place in another one. A context without a generator (the protocol's default) fails the call with `OutOfMemory` instead of placing it predictably. A nonzero `hint` is still the floor of the search and takes no draw. This supersedes MM-002 and MM-057 where they leave the draw to the caller.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec gave the entropy and the region and not who draws; LibTessera sends `hint` 0 by default and for every thread stack (LT-019), so against this package such a call failed. One draw width serves both rows because the kernel cannot tell a stack from a heap span and the table gives both 30 bits. The draw is one generator call and the search is the existing gap search, so placement costs what a hinted placement costs. Failing without a generator keeps a composition that forgot to supply one from handing out the same addresses in every process.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1700, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
