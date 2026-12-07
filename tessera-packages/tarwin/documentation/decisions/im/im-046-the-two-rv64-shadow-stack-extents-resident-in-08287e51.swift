import DocKit

/// DocKit conversion of `IM-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-046 — The two rv64 shadow-stack extents resident in the kernel image — the entry assembly's…", path: "tarwin/decisions/im/im-046-the-two-rv64-shadow-stack-extents-resident-in-08287e51")
enum DecisionIM046TheTwoRv64ShadowStackExtents08287E51 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The two rv64 shadow-stack extents resident in the kernel image — the entry assembly's first stack and the composition's bootstrap lanes — are physical extents passed to the first `ArchTables` encoding. Their data-class pages use `rvSupervisorShadowStackPage` in both the upper-half image mapping and the identity transition window. A large leaf whose span intersects either extent is refused by the encoding, and `KernelBootTables` probes a large leaf before choosing it so that refusal falls back to page leaves rather than failing the image mapping. The composition's later table walk does not carry the special ranges: they are construction facts of the image's first mappings, while new thread shadow memory uses IM-045's shadow-table encoding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3 and §25.2 make Zicfiss mandatory on rv64, but do not say how memory inside the image's writable data segment can become shadow memory. The first context initialization writes with `ssamoswap` and the first switch pushes with `sspush` before the bootstrap can remap anything, so an ordinary writable leaf is not merely weaker: the boot cannot proceed. Splitting only the intersecting large leaves preserves the image mapping contract without redesigning the image format or giving the linker another protection class.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2289, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
