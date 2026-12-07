import DocKit

/// DocKit conversion of `MM-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-050 — MemoryCachePolicy lives in KCore, shared by the memory manager and the architecture…", path: "tarwin/decisions/mm/mm-050-memorycachepolicy-lives-in-kcore-shared-by-the-memory-ed6be877")
enum DecisionMM050MemorycachepolicyLivesInKcoreSharedByED6BE877 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `MemoryCachePolicy` lives in KCore, shared by the memory manager and the architecture packages. aarch64 encodes it as MAIR index 0=WB/1=Device-nGnRnE/2=normal-NC (write-combining)/3=Device-nGnRE (uncached) in leaf bits [4:2]; x64 reprograms PAT entry 6 to WC and uses reset entries 0=WB and 3=UC for uncached and device; rv64 uses PBMT PMA/NC/IO with write-combining and uncached sharing NC.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.4 leaves page-table writes to the architecture layer, so the object policy from MM-038 needs an exact per-ISA attribute encoding. KCore is the only dependency shared by both layers without inversion; the ISA encodings use the weakest architected type that satisfies each policy, since arm64 has no write-combining type, x64 no separate device type, and Svpbmt only three overrides.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 641, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
