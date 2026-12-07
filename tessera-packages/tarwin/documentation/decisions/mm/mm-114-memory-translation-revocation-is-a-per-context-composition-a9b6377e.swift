import DocKit

/// DocKit conversion of `MM-114` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-114 — Memory translation revocation is a per-context composition object that validates exact…", path: "tarwin/decisions/mm/mm-114-memory-translation-revocation-is-a-per-context-composition-a9b6377e")
enum DecisionMM114MemoryTranslationRevocationIsAPerA9B6377E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Memory translation revocation is a per-context composition object that validates exact page extents, targets only CPUs whose scheduler snapshot names the same ASID/PCID, and forwards one scoped base/size plus the shootdown ticket to architecture-supplied broadcast, local-invalidation and IPI closures. Whole-context revocation uses zero base and size and is required before the context identity is reused; backing reuse waits for shootdown completion rather than operation delivery.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §18.3 requires architecture broadcast invalidation where available and IPIs otherwise, while §13 backing release cannot be ordered behind mere metadata removal. The memory layer must not depend on one ISA or invent instruction encodings, so it centralizes extent validation, context matching and completion evidence while the architecture/platform layer retains exact instructions, barriers and delivery.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 833, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
