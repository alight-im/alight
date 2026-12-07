import DocKit

/// DocKit conversion of `HS-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HS-010 — Threads are host threads. tarwin-sched keeps the class, deadline and donation state…", path: "tarwin/decisions/hs/hs-010-threads-are-host-threads-tarwin-sched-keeps-the-cdeb86d6")
enum DecisionHS010ThreadsAreHostThreadsTarwinSchedCDEB86D6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Threads are host threads. `tarwin-sched` keeps the class, deadline and donation state; the hosted layer applies it with pthread QoS classes, `thread_policy_set` and work intervals (`os_workgroup`). XNU does the dispatching.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted.md section 3
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 558, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
