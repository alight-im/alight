import DocKit

/// DocKit conversion of `SE-056` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-056 — Code-signing state and entitlement records (section 25.2) live in two tables of…", path: "tarwin/decisions/se/se-056-code-signing-state-and-entitlement-records-section-25-1c0dad15")
enum DecisionSE056CodeSigningStateAndEntitlementRecords1C0DAD15 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Code-signing state and entitlement records (section 25.2) live in two tables of fixed-size SE-049 records, `ProtectedCodeSigningTable` and `ProtectedEntitlementTable` in `tarwin-security/Sources/TarwinSecurity/ProtectedRecordTables.swift`, over pages the architecture exposes through `ProtectedRecordPages` (read through the read-only mapping; write only through the per-CPU alias the gated writer opens for the one page holding the record). A loaded image instance is named by `CodeSigningReference` (slot and the generation the slot had when named), a process's record by its slot and its never-reused kernel object identifier, so a reference kept past unload or exit names nothing. Which slots are free is a chain of slot numbers in ordinary kernel memory: it is bookkeeping, not authority. A chain that leads to a live slot makes the naming store an overwrite the gate refuses; a free slot whose words no longer decode, or whose generation is exhausted, is dropped from the chain for good; a link outside the table ends the chain. Slot numbers taken from a reference are masked with `speculationSafeIndex` (SE-052). An entitlement record is installed from the signed mask and the job ceiling and afterwards only narrows.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §25.2 lists code-signing state and entitlement records as protected data and §25.2.1 fixes how a store is made, but neither says how the records are found, allocated or named. Keeping only the records protected keeps every gated store one record on one page, and makes corruption of the allocator unable to grant anything; generation and koid naming closes reuse of a slot without a search. Each operation touches one record, so cost does not grow with the table (benchmark `testProtectedRecordTablesAtScale`, one million images and processes).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2393, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
