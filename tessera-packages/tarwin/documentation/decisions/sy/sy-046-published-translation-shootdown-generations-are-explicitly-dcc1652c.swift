import DocKit

/// DocKit conversion of `SY-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-046 — Published translation-shootdown generations are explicitly abandonable.", path: "tarwin/decisions/sy/sy-046-published-translation-shootdown-generations-are-explicitly-dcc1652c")
enum DecisionSY046PublishedTranslationShootdownGenerationsAreExplicitlyDCC1652C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Published translation-shootdown generations are explicitly abandonable. `TranslationShootdown.abandon` first preserves completion when every captured target has already acknowledged; otherwise, while the scratch gate and generation reservation are both still held, it retires the active ticket, withdraws exactly that ticket from every captured mailbox, reports the pre-withdrawal unacknowledged entry count, and only then admits a repair generation. Cancelled requests use the following even value, never a servable ticket, and acknowledgment performs a post-publication request recheck so cancellation or retry racing target service can never be reported as accepted completion evidence. Completion polling reads the active ticket and performs its terminal transition inside the same scratch-gate critical section, refining SY-044's final-transition placement; architecture invalidation, IPI delivery and residency predicates remain outside it. The interrupt-safe abandonment form masks the complete evidence-snapshot/withdrawal edge.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SY-036 made failed unpublished starts retryable, but once a generation had been published there was no bounded recovery when a captured target CPU was removed, stopped accepting IPI service or never completed invalidation: every later shootdown returned `busy` even though waiting could never make the needed translation evidence appear. Abandonment must not make backing reusable — only a completed repair can do that — but it must make that repair possible and keep stale target work from satisfying it. Moving the completion terminal transition into the existing bounded scratch-gate section is the root ordering fix: otherwise a poll whose scan overlapped cancellation could mistake withdrawn requests for acknowledged evidence. The added gate work is one atomic transition, while abandonment's scan and cancellation remain proportional to the captured target count rather than machine width. Tests: `TranslationShootdownTests` abandonment cancellation/repair, acknowledged-completion and interrupt ordering cases; benchmark: `testSparseTargetAbandonmentBenchmarkAtPhysicalCPUScale`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3125, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
