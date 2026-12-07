import DocKit

/// DocKit conversion of `SE-065` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-065 — Protected translation tables occupy a caller-chosen region of whole pages at the end of…", path: "tarwin/decisions/se/se-065-protected-translation-tables-occupy-a-caller-chosen-region-5224cd7d")
enum DecisionSE065ProtectedTranslationTablesOccupyACaller5224CD7D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Protected translation tables occupy a caller-chosen region of whole pages at the end of `KernelProtectedData`'s protected run, after the fixed code-signing, entitlement and resource records. The memory manager addresses entries by a zero-based 64-bit word index inside that region, never by a port-wide word; the checked index is also passed through `speculationSafeIndex` before every access because virtual-address bits can influence which entry a memory operation edits. `KernelProtectedData.writeProtectedPageTableEntry` opens exactly the containing page's per-CPU alias or key, decodes the hardware entry itself, asks the memory manager's exact physical-role lookup, and stores only the validated word. It uses no table-allocation lock, so independent entries can change on different CPUs at once; the memory manager serializes ownership of each table and withdraws translations before changing a target page's role. `readPageTableEntry` is the matching read-only lookup. The role callback is an any-context, allocation-free indexed lookup because it runs with interrupts masked inside the gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.2 lists page tables as protected data and section 25.2.1 requires every write to them to pass the gated writer's invariants, but does not say how translation-table storage shares the protected run with the fixed records. Keeping the region after those records preserves their existing layout while making overlap impossible by construction. A region-local index lets the memory manager allocate tables of any architecture without exposing authority to write unrelated protected records. Keeping table-entry writes outside the fixed-record allocation lock avoids making memory management scale with unrelated CPUs; safety comes from per-CPU writer exclusion, exact hardware validation and the memory manager's role-withdrawal ordering, not from serializing every independent translation update.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 262, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
