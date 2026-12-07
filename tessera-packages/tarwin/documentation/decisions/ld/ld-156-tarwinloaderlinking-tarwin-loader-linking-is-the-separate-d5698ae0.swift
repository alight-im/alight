import DocKit

/// DocKit conversion of `LD-156` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-156 — TarwinLoaderLinking (tarwin-loader/linking) is the separate module-linking package.", path: "tarwin/decisions/ld/ld-156-tarwinloaderlinking-tarwin-loader-linking-is-the-separate-d5698ae0")
enum DecisionLD156TarwinloaderlinkingTarwinLoaderLinkingIsTheD5698AE0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinLoaderLinking` (`tarwin-loader/linking`) is the separate module-linking package. Its first operation, `planModuleDependencyOrder`, derives the dependency edges of an authenticated closure directly from `.tirload` import records, canonicalizes and deduplicates them in caller-pinned storage, rejects a missing module or cycle as an unlinked closure, and emits the eager order in which every dependency precedes its dependents. Module-name input is strictly sorted by raw UTF-8 bytes so lookup is binary; extraction is one pass over imports plus an in-place heap sort of edges, never a scan of every edge per module.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md section 7.2 requires eager binding against already loaded images and frameworks loaded in turn, while `planEagerImageLoadOrder` intentionally consumes an already canonical graph and had no producer. Keeping graph extraction in a package of its own lets the loader core remain record primitives and lets kernel composition prove a whole closure's order independently of the process-memory installer. Tests: `TarwinLoaderLinkingTests/ModuleDependencyPlanTests`; benchmark: `testPlanningCostDoesNotGrowWithEarlierLargeClosurePlans`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2961, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
