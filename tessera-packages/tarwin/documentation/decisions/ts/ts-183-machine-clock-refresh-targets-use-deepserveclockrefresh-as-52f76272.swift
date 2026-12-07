import DocKit

/// DocKit conversion of `TS-183` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-183 — Machine clock-refresh targets use deepServeClockRefresh as the package-boundary remote…", path: "tarwin/decisions/ts/ts-183-machine-clock-refresh-targets-use-deepserveclockrefresh-as-52f76272")
enum DecisionTS183MachineClockRefreshTargetsUseDeepserveclockrefresh52F76272 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Machine clock-refresh targets use `deepServeClockRefresh` as the package-boundary remote half of the rendezvous. Service samples the exact owed ticket, refreshes the owning CPU's lane and architectural comparator from the already-published kernel clock, and only then acknowledges that ticket. A missing kernel snapshot is left unacknowledged; abandonment and retry that supersede the sampled ticket produce explicit `superseded` evidence, never completion for either generation. The interrupt-safe form masks before the ticket sample and restores only after acknowledgment or refusal.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TS-182 established machine completion evidence, but the remote half remained a documented sequence of three separate calls every kick receiver had to reproduce correctly. A receiver that acknowledged before comparator repair, treated a failed snapshot as completion, or allowed an abandoned ticket to satisfy a retry would make UTC correction appear machine-wide while some CPUs still ran stale Boot projections. The package boundary service makes the ordering structural while preserving retry uncertainty instead of hiding it. Tests: `DeepClockRefreshRendezvousTests` target-service acknowledgment, no-request, interrupt ordering and supersession cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 157, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
