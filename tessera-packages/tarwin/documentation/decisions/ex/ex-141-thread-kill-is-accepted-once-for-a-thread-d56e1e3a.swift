import DocKit

/// DocKit conversion of `EX-141` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-141 — Thread.kill is accepted once, for a thread that has started: it marks the thread, gate…", path: "tarwin/decisions/ex/ex-141-thread-kill-is-accepted-once-for-a-thread-d56e1e3a")
enum DecisionEX141ThreadKillIsAcceptedOnceForD56E1E3A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Thread.kill` is accepted once, for a thread that has started: it marks the thread, `gate` then answers stop for it, and `CallMachine.stop` is told. A thread that never started, was already killed, has stopped, or whose process is exiting is `BadState`; so is a scheduling change on a killed or stopped thread, while a created thread may be given its class before it starts. For `Thread.setQos` and `Thread.setRealtime` the job's QoS ceiling is checked first (`AccessDenied`), then the realtime entitlement for class 5 and for a reservation (`NotEntitled`), then `CallMachine.apply` asks the scheduler, which refuses class 5 for a thread with no reservation (`Unsupported`) and may refuse a reservation it cannot admit.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 says a kill takes effect at the next safe point but not what a second kill or a kill before start returns; the provider contract makes never-started and terminated `BadState`, and a mark makes the stop hold even if the scheduler's notice is late. The order of the checks is the hosted kernel's, so both kernels answer alike.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 931, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
