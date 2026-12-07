import DocKit

/// DocKit conversion of `DV-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-057 — Driver health is scheduled per process instance with monotonic nonzero ping generations.", path: "tarwin/decisions/dv/dv-057-driver-health-is-scheduled-per-process-instance-with-ccb478f7")
enum DecisionDV057DriverHealthIsScheduledPerProcessCCB478F7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Driver health is scheduled per process instance with monotonic nonzero ping generations. The first ping is due one family interval after the instance becomes supervised. A ping is expired only when its complete interval has elapsed, so an answer at the deadline is late; expiry of a nonfatal first miss makes the next ping due immediately. Only the exact outstanding generation before its deadline clears the consecutive-miss streak. Late, duplicate, unknown or previous-instance answers are ignored. A delayed manager timer counts only the one ping actually outstanding rather than retroactively manufacturing unsent pings. Two consecutive expired pings declare the instance hung exactly once and enter the ordinary `.hung` restart path. Because bootstrap health belongs to the process rather than one node, declaration fans out through exact shared-process membership in ascending node order; the process kill is deduplicated by the shell while every member's own supervisor enters restart.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.4 requires interval pings and hangs after two consecutive unanswered intervals but does not define initial phase, deadline inclusivity, answer correlation, delayed timers or integration with restart. Generation binding is required because asynchronous bootstrap-channel answers otherwise can satisfy the wrong ping or even the wrong process instance. Counting only sent pings keeps the failure evidence exact: the specification judges driver answers, not scheduler outages. Feeding declaration into the ordinary supervisor path ensures budget, backoff, teardown and DK-0010/DK-0011 behavior cannot diverge from crash handling; exact membership fanout is required because §8.6 makes a shared-process crash a failure of every node it serves.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1165, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
