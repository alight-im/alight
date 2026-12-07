import DocKit

/// DocKit conversion of `HK-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-001 — The hosted kernel resolves a 32-bit wait-on-address PI word through the registered live…", path: "tarwin/decisions/hk/hk-001-the-hosted-kernel-resolves-a-32-bit-wait-46480bec")
enum DecisionHK001TheHostedKernelResolvesA3246480BEC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The hosted kernel resolves a 32-bit wait-on-address PI word through the registered live thread table and keeps one `WaitPropagation` graph in `KernelState`. Blocking installs a `.waitOnAddress` edge from waiter to owner, requeue replacement replaces that edge, and wake, timeout or cancellation removes it before the pending call is retired. Every edge change recomputes transitive propagated classes for registered threads and applies them through the scheduler heart.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 makes the PI wait word useful only if the kernel can resolve its owner and propagate priority while the waiter remains blocked. Returning owner zero would silently disable the required propagation, while pending-call ownership makes the queue events the exact lifetime boundary without changing object waits, port waits or sleeps whose owner is zero.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 857, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
