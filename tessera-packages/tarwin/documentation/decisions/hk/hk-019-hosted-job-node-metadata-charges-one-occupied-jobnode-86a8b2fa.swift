import DocKit

/// DocKit conversion of `HK-019` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-019 — Hosted job-node metadata charges one occupied JobNode stride to the sole live process…", path: "tarwin/decisions/hk/hk-019-hosted-job-node-metadata-charges-one-occupied-jobnode-86a8b2fa")
enum DecisionHK019HostedJobNodeMetadataChargesOne86A8B2FA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted job-node metadata charges one occupied `JobNode` stride to the sole live process family sustaining the registration. The family is the union of processes holding or receiving the job handle in IPC and the member processes (including descendants) that keep the tree node alive after handles close. Sharing, transit, dead members, or no live family make the node external; the root job is boot infrastructure and never charged. Node removal through last-handle-close reconciliation releases the charge, and unused job-table capacity remains kernel slack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes object kernel memory in process footprint, but a job node is not a simple movable object: after the last handle closes its lifetime is sustained by member processes and child jobs rather than user reachability. Union ownership is the narrowest honest rule because either a handle or a member can keep the node alive, and a sole surviving process family is exactly the owner whose exit or close reclaims the storage. Charging the minting or parent job would reproduce creator-owner accounting that the rest of the footprint rules reject.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1002, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
