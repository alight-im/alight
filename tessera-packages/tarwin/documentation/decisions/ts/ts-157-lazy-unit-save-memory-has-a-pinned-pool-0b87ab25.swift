import DocKit

/// DocKit conversion of `TS-157` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-157 — Lazy-unit save memory has a pinned-pool implementation in TarwinSchedPorts…", path: "tarwin/decisions/ts/ts-157-lazy-unit-save-memory-has-a-pinned-pool-0b87ab25")
enum DecisionTS157LazyUnitSaveMemoryHasA0B87AB25 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Lazy-unit save memory has a pinned-pool implementation in `TarwinSchedPorts`: `LazyVectorAreaPlan` lays out aligned machine-sized slots in caller-pinned memory, `LazyVectorUnitBank` assigns one slot at the unit's first-use trap and keeps it fixed until thread teardown, and `LazyVectorAreas` composes the independent SVE, SME and AMX banks. The storage interface is split into `prepareArea`, which may do that bounded first-use assignment, and `area`, the context-switch lookup, which never allocates. Each bank indexes live assignments with an intrusive treap keyed by the never-reused thread koid and prioritized by a mixed koid; exhausted capacity refuses first use. Its free-list head, tree root and live count live in caller-pinned `LazyVectorAreaBankState`, so copying the generic storage handle cannot diverge the bank. A newly assigned slot is cleared before the enable can use it, and thread teardown releases all unit slots together.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.10 rule 3 requires per-thread lazy state but does not say who owns its memory or when it appears. A context switch cannot allocate or fail memory work after the scheduler has chosen a thread, while the first-use trap is the one bounded point at which absence of storage can refuse the unit. Fixed caller-pinned slots preserve the kernel's no-implicit-allocation rule and exact machine-sized alignment without hard-coding scalable vector lengths; clearing on assignment prevents recycled memory from becoming another thread's initial state. The treap follows the kernel's existing koid-index pattern so lookup cost follows the fixed resident capacity rather than scanning slots or unrelated threads, and pinned whole-bank state follows the same stores' rule that the lock rather than Swift value copying is the synchronization boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2494, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
