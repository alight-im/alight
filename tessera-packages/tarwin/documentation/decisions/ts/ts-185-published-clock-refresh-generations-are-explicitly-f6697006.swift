import DocKit

/// DocKit conversion of `TS-185` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-185 — Published clock-refresh generations are explicitly abandonable.", path: "tarwin/decisions/ts/ts-185-published-clock-refresh-generations-are-explicitly-f6697006")
enum DecisionTS185PublishedClockRefreshGenerationsAreExplicitlyF6697006 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Published clock-refresh generations are explicitly abandonable. `DeepClockRefreshRendezvous.abandon` first preserves completion when every captured target has already acknowledged; otherwise it retires the active ticket, withdraws exactly that ticket from every captured mailbox while the generation reservation is still held, reports the pre-withdrawal unacknowledged count, and only then admits a repair generation. Cancelled requests use the following even value, never a servable ticket, and acknowledgment performs a post-publication request recheck so a cancellation or retry racing the target service can never be reported as accepted completion evidence for the wrong generation.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-182 made failed unpublished starts retryable, but once a generation had been published there was no way to recover when a captured target CPU was removed, stopped accepting refresh delivery or never completed its service: every later clock transition returned `busy` forever even though the clock publication itself could not be rewound. Machine ownership needs a bounded recovery operation that does not pretend the lost refresh completed. The cancellation and acknowledgment ordering is conservative in the correct direction: uncertainty is explicit, stale target work cannot satisfy a repair, and a generation whose evidence had in fact already converged is still completed rather than discarded. Tests: `DeepClockRefreshRendezvousTests` abandonment cancellation/repair and acknowledged-completion cases; embedded instantiation: `checkDeepClockRefreshRendezvousInstance`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 129, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
