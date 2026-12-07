import DocKit

/// DocKit conversion of `TS-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-060 — EEVDF lag is frozen exactly when a thread leaves the runnable set and is carried…", path: "tarwin/decisions/ts/ts-060-eevdf-lag-is-frozen-exactly-when-a-thread-8c55fe99")
enum DecisionTS060EevdfLagIsFrozenExactlyWhen8C55FE99 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        EEVDF lag is frozen exactly when a thread leaves the runnable set and is carried unchanged through sleep, class migration and CPU migration until its next wake. Blocking closes the in-flight request at its consumed virtual-service position; the wake starts a fresh request at the current class clock plus or minus that frozen lag. A newly created or never-runnable thread starts at the current class clock with zero lag.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 12.2 requires EEVDF but does not define sleeper lag. Freezing is the narrowest reading of lag as service already owed or over-consumed: clamping positive lag at wake erases earned fairness, while leaving the absolute virtual start untouched manufactures additional lag as other threads advance the class clock during sleep. Closing the request prevents a blocked thread from resuming stale slice state without also discarding negative lag and enabling a sleep reset exploit.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1188, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
