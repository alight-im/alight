import DocKit

/// DocKit conversion of `MM-115` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-115 — Memory.unmap, Memory.protect and Memory.decommit invoke the context's…", path: "tarwin/decisions/mm/mm-115-memory-unmap-memory-protect-and-memory-decommit-invoke-94c9c9e3")
enum DecisionMM115MemoryUnmapMemoryProtectAndMemory94C9C9E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.unmap`, `Memory.protect` and `Memory.decommit` invoke the context's translation-revocation boundary after full validation and before metadata or backing mutation. The boundary must synchronously remove or replace the affected published translations and finish the TLB shootdown; failure returns OutOfMemory before any visible state changes. Protect may revoke translations outright because later faults republish them under the new metadata. The default no-op boundary is valid only for compositions that never publish guest translations, such as the hosted harness.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Metadata removal alone does not invalidate translations already cached by CPUs or devices, while object backing cannot safely be reused until invalidation completes. Tarwin §18.3 makes the exact instructions architecture-specific, so the memory call surface orders the operation and the context composes `MemoryTranslationRevocation` with its page-table implementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 838, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
