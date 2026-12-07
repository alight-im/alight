import DocKit

/// DocKit conversion of `MM-066` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-066 — Memory.lock and Memory.unlock are valid only for objects created with Discardable…", path: "tarwin/decisions/mm/mm-066-memory-lock-and-memory-unlock-are-valid-only-31db8325")
enum DecisionMM066MemoryLockAndMemoryUnlockAre31DB8325 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.lock` and `Memory.unlock` are valid only for objects created with Discardable; other Memory objects fail BadState. Slice creation does not turn a shared or copy-on-write window into a Discardable object by itself.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera scopes both calls to Discardable objects. Treating the option as object state prevents ordinary memory from becoming silently purgeable after creation, while the mechanism already gives slices their own purge state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 730, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
