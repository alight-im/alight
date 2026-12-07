import DocKit

/// DocKit conversion of `HK-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-016 — Hosted operation-timeout metadata charges one occupied internal TarwinTime.TimerSlot…", path: "tarwin/decisions/hk/hk-016-hosted-operation-timeout-metadata-charges-one-occupied-e8787c3a")
enum DecisionHK016HostedOperationTimeoutMetadataChargesOneE8787C3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted operation-timeout metadata charges one occupied internal `TarwinTime.TimerSlot` stride for each armed wait timeout to the live process that owns the pending continuation. These slots are not user timer objects and cannot move through handles or IPC; wake, timeout, cancellation and process termination release the armed slot and therefore the charge. Unused global one-shot capacity remains kernel slack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes kernel memory in process footprint, while §§10.5 and 15 require bounded kernel timeout state for blocked operations but do not assign that storage to a process. The slot exists only because the calling process established a finite pending operation and disappears with that same continuation, so continuation-process ownership is the narrowest lifetime-exact rule. It must not follow a wait target, donation owner or destination port because none of those objects controls the timeout slot lifetime.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 999, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
