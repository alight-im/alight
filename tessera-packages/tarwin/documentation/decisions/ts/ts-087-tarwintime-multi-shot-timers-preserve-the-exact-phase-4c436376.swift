import DocKit

/// DocKit conversion of `TS-087` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-087 — TarwinTime multi-shot timers preserve the exact phase first + n * period rather than…", path: "tarwin/decisions/ts/ts-087-tarwintime-multi-shot-timers-preserve-the-exact-phase-4c436376")
enum DecisionTS087TarwintimeMultiShotTimersPreserveThe4C436376 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TarwinTime multi-shot timers preserve the exact phase `first + n * period` rather than reanchoring at interrupt or consumer delivery. One drain advances by the whole number of expired periods with one division and bounded multiplication checks, reports that count as the completion's expiration count, reports the actual drain instant as the fire instant, and keeps the cancellation key and wake-source mark unchanged across automatic requeueing. Periodic slack is capped from the period rather than the lead time before the first shot, and the same slack width is reapplied with saturation to each phase. If the next phase is not representable in the clock's UInt64 nanosecond range, the current packet is terminal (`more == false`) and the timer is removed instead of becoming a zero-time interrupt source.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera's Timer.setPeriodic contract requires multi-shot completions, expiration counts and `flags.MORE`, while Tarwin section 17 does not define periodic phase or catch-up arithmetic. Reanchoring at delivery accumulates drift and iterating once per missed period makes a long sleep or overloaded consumer proportional to history. Exact-phase arithmetic is constant-time and matches the observable period contract. Using the period for tolerance prevents a distant first shot from widening every later coalescing window; end-of-time removal is the only fail-closed behavior because no further instant can be represented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1448, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
