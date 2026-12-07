import DocKit

/// DocKit conversion of `IM-005` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-005 — Startup randomization places the direct map, allocator regions, per-CPU areas and…", path: "tarwin/decisions/im/im-005-startup-randomization-places-the-direct-map-allocator-f9cc58ae")
enum DecisionIM005StartupRandomizationPlacesTheDirectMapF9CC58AE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Startup randomization places the direct map, allocator regions, per-CPU areas and kernel stacks in four fixed disjoint windows below the image region (2^46, 2^45, 2^43 and 2^43 bytes from the bottom of the upper 2^47). Each base is drawn from its own fresh generator word, uniformly over every granule-aligned base at which the range fits, by rejecting the biased tail (never reusing a rejected word, at most eight words per range, failing closed). The direct map slides by 1 GiB with 4 KiB pages and 32 MiB with 16 KiB pages; the others by one last-level block.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.6 requires these ranges to be randomized separately from the image and each other at startup; §13.14 lists the kernel stacks alongside them. Disjoint windows make independence structural rather than a property of collision retries; rejection sampling keeps every position equally likely.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2005, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
