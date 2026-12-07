import DocKit

/// DocKit conversion of `PR-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-031 — Hook identifiers are dense: a ProbeHookDirectory over caller-provided storage assigns…", path: "tarwin/decisions/pr/pr-031-hook-identifiers-are-dense-a-probehookdirectory-over-e743ced2")
enum DecisionPR031HookIdentifiersAreDenseAProbehookdirectoryE743CED2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hook identifiers are dense: a `ProbeHookDirectory` over caller-provided storage assigns identifier `index + 1` as each kernel site registers at boot, and resolves an identifier by index. Registration order is part of the kernel build, so identifiers are private to one train.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PR-010 already makes the manifest's hook identifier exact, nonzero and train-private. A dense table makes attach-time lookup one bounds check however many hook points the kernel has, with no allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 362, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
