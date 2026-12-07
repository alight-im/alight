import DocKit

/// DocKit conversion of `SY-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-027 — tarwin-sync/advanced (TarwinSyncAdvanced) is a layer-2 package with tarwin-sync for the…", path: "tarwin/decisions/sy/sy-027-tarwin-sync-advanced-tarwinsyncadvanced-is-a-layer-2-e40bb50a")
enum DecisionSY027TarwinSyncAdvancedTarwinsyncadvancedIsAE40BB50A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-sync/advanced` (`TarwinSyncAdvanced`) is a layer-2 package with `tarwin-sync` for the section 15 semantics whose composition is larger than the primitive itself. Its retry-bounded sequence lock keeps the odd/even retrying-reader protocol unchanged; after a caller-chosen number of losses the reader may exclude writers through the same writer gate for one short copy. Retry limit zero is an immediate locked copy, while `probe` reports instability without fallback for callers that choose another algorithm.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §15.1 names a retrying SeqLock but does not say how a reader makes progress under a writer stream. Bounding only the sequence-retry loop preserves the lock-free fast path and does not pretend the spin gate is a fair sleeping lock. The package is unnamed in §36.1 and depends only on `tarwin-sync`, so layer 2 is the lowest layer not below any dependency.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2981, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
