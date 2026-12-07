import DocKit

/// DocKit conversion of `OB-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-096 — HostedCounters carries the two counter hooks of CounterCallMachine: withCpuCounters…", path: "tarwin/decisions/ob/ob-096-hostedcounters-carries-the-two-counter-hooks-of-6b820a22")
enum DecisionOB096HostedcountersCarriesTheTwoCounterHooks6B820A22 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedCounters` carries the two counter hooks of `CounterCallMachine`: `withCpuCounters` runs a body on the calling hosted CPU's `CpuCounters` through the same interrupt-masked ownership path as the rest of the composition, and `reapCountersElsewhere` makes every other online CPU reap through the machine's remote-call mechanism and waits for it. `HostedCounters.stop` now uses those hooks inside `CpuCounters.stop` rather than emulating the call with an empty `elsewhere` and a second machine-wide pass. Use off a hosted CPU or re-entering the counters is a composition error.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The session call layer defines exactly two machine hooks for counters, but the hosted composition previously made callers reproduce them and implemented stop as a two-pass approximation. Exposing the hooks once keeps ownership, masking and remote-call behavior in the package that already owns them; excluding the calling CPU from the remote reap is also the exact contract, since `CpuCounters.stop` has already reaped it. The existing hosted session tests, including collection of a system session from two other CPUs and the 40,000-session switch-cost benchmark, exercise the refactored path.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2900, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
