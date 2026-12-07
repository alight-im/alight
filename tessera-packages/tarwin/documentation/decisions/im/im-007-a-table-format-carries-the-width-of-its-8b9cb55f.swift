import DocKit

/// DocKit conversion of `IM-007` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-007 — A table format carries the width of its root index separately (aarch64's 47-bit kernel…", path: "tarwin/decisions/im/im-007-a-table-format-carries-the-width-of-its-8b9cb55f")
enum DecisionIM007ATableFormatCarriesTheWidth8B9CB55F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A table format carries the width of its root index separately (aarch64's 47-bit kernel half under a 16 KiB granule resolves one bit at the root), a pool can be adopted at another address of the same pages without zeroing (`KernelBootTables(encoding:adopting:physical:usedPages:)`) so the stage running at the virtual base continues the tables the physical stage began, `clearRoot` drops a range rather than a whole root, and an image with an empty protection class maps the remaining classes. `KernelStartupLayout` computes all four bases before it stores any property.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §7.5 and §13.14 do not say how the first tables are continued across the change of address. The stored properties are immutable because the mutable form, assigned in a loop over the ranges, came out of the Embedded x64 optimizer with all four bases zero; the direct map then coincided with physical addresses.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2250, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
