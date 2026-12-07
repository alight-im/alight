import DocKit

/// DocKit conversion of `TS-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-101 — Core scheduling (§25.8) is enforced where a thread is selected.", path: "tarwin/decisions/ts/ts-101-core-scheduling-25-8-is-enforced-where-a-35b9f324")
enum DecisionTS101CoreScheduling258IsEnforced35B9F324 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Core scheduling (§25.8) is enforced where a thread is selected. The hardware threads of a vulnerable core attach their run queues to one shared `SchedulerIsolatedCore`; each selection reads what the siblings execute and publishes its own result, so siblings execute threads of one job or idle whatever placement did. The job compared is that of the executing machine thread, so a donated server (§12.5) counts as its own job, not the caller's. A CPU whose best thread belongs to another job stays idle and holds it; a hold claims the core with a single queue's precedence (§12.2): a Deadline or higher-class hold takes the core at once, an equal-class hold at the incumbent's slice end, a lower-class hold once it has waited past its class's starvation bound. The yielding CPU grants the turn, and a granted thread runs one slice before an ordinary hold can take the core back. Only each CPU's best thread is compared; a matching thread deeper in a queue does not run early. A thread's job is recorded by the wake path and travels with migration; it cannot change while the thread is runnable. Wake placement keeps preferring a core of the same job and, when none exists, queues the thread behind the other job rather than refusing the wake.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.8 states the rule in one line and names no mechanism. Placement-time gating alone lets a queue that holds two jobs put the second on the CPU when the first blocks, and refusing placement leaves a runnable thread nowhere. Deciding at selection makes the rule hold by construction; reusing §12.2's precedence and bounds keeps class order and starvation guarantees across the core; comparing only the best thread keeps every selection constant-cost in the number of runnable threads, at the price of some forced idle time.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1612, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
