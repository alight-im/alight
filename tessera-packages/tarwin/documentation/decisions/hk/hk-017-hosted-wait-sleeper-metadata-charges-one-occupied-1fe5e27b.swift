import DocKit

/// DocKit conversion of `HK-017` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-017 — Hosted wait-sleeper metadata charges one occupied AddressSleeper stride for each…", path: "tarwin/decisions/hk/hk-017-hosted-wait-sleeper-metadata-charges-one-occupied-1fe5e27b")
enum DecisionHK017HostedWaitSleeperMetadataChargesOne1FE5E27B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted wait-sleeper metadata charges one occupied `AddressSleeper` stride for each pending continuation to the live process whose syscall is blocked. The sleeper belongs to exactly one continuation whether it parks in the address-wait or object-wait queue; wake, timeout, cancellation and process termination remove the pending continuation and release the charge. The wait key, observed object, destination port and donation target do not own this storage, and unused queue capacity remains kernel slack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §13.13 includes kernel memory in process footprint, while §15 requires bounded blocking state for sync, object and port waits but does not assign sleeper storage to a process. A pending continuation is created only after the sleeper arm succeeds and is removed with that same blocked operation, so continuation-process ownership is the narrowest lifetime-exact rule. Charging any target object would confuse the reason for waiting with the memory held while the caller cannot run.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1000, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
