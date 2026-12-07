import DocKit

/// DocKit conversion of `KC-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-002 — Translation-context identities (aarch64/rv64 ASID, x64 PCID) come from one caller-owned…", path: "tarwin/decisions/kc/kc-002-translation-context-identities-aarch64-rv64-asid-x64-pcid-7d4ddb57")
enum DecisionKC002TranslationContextIdentitiesAarch64Rv64Asid7D4DDB57 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Translation-context identities (aarch64/rv64 ASID, x64 PCID) come from one caller-owned fixed-bitmap allocator in KCore, lowest-free-first, capacity a boot input fixed by the machine width. Reuse is exact because release requires the composition to have already invalidated every translation of the retired identity; that invalidation is composition work.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Process launch composition needs per-process context identity for the invalidation operands of MM-052, and nothing allocated those identities. The width differs per ISA and machine, so the allocator cannot fix a capacity; the bitmap is caller-owned for the same no-implicit-allocation reason as KC-001.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 584, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
