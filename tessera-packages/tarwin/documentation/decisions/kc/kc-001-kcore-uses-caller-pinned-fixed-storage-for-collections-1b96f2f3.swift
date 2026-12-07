import DocKit

/// DocKit conversion of `KC-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-001 — kcore uses caller-pinned fixed storage for collections, bitsets, trees and per-CPU…", path: "tarwin/decisions/kc/kc-001-kcore-uses-caller-pinned-fixed-storage-for-collections-1b96f2f3")
enum DecisionKC001KcoreUsesCallerPinnedFixedStorage1B96F2F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        kcore uses caller-pinned fixed storage for collections, bitsets, trees and per-CPU variables; duplicate intrusive keys and zero-size kernel allocation requests fail closed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the required kernel-standard-library mechanisms but not their internal APIs. Caller storage preserves the no-implicit-allocation rule; failure is safer than wraparound, aliasing or a meaningless empty allocation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 583, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
