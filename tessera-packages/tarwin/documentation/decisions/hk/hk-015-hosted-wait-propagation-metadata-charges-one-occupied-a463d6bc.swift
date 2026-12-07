import DocKit

/// DocKit conversion of `HK-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-015 — Hosted wait-propagation metadata charges one occupied WaitPropagationSlot stride for…", path: "tarwin/decisions/hk/hk-015-hosted-wait-propagation-metadata-charges-one-occupied-a463d6bc")
enum DecisionHK015HostedWaitPropagationMetadataChargesOneA463D6BC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted wait-propagation metadata charges one occupied `WaitPropagationSlot` stride for each active donation edge to the live process executing the waiting thread. The donation target may belong to another process but neither allocates nor controls the waiter-side edge slot. Wake, timeout, cancellation and process termination remove the edge and therefore the charge; inactive global edge capacity remains kernel slack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes kernel memory in process footprint and §15.2 requires priority propagation while a thread remains blocked, but does not assign the fixed graph storage to a process. The slot exists because the waiter entered the blocked operation and disappears when that same wait ends, so waiting-process ownership is the narrowest lifetime-exact rule. Charging the donation target would confuse scheduling ownership with memory ownership and could charge a process unable to end the wait.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 998, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
