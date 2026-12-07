import DocKit

/// DocKit conversion of `IP-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-053 — Dedicated ring polling is three pieces.", path: "tarwin/decisions/ip/ip-053-dedicated-ring-polling-is-three-pieces-ringpolldirectory-80eccead")
enum DecisionIP053DedicatedRingPollingIsThreePieces80ECCEAD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Dedicated ring polling is three pieces. `RingPollDirectory` (`tarwin-ipc/Sources/TarwinIPC/RingPollDirectory.swift`) records every ring port under its owner process and which CPU, if any, is dedicated to that process: one CPU serves one process, one process holds one CPU, and a grant that arrives after the ports exist covers them. `grantRingPolling` admits a grant only when the `RingPollingPolicy` the composer supplies from the `Power` resource's policy allows that process on that CPU. `ringPollPass` is the body of the CPU's loop: a bounded number of `PortObject.pollTurn` calls, round robin over the process's ports, reporting `.quiet` once a whole round consumed nothing so the loop can relax the CPU without ever waiting for a notification. A polled ring is in the busy state of Appendix A.4: the kernel side neither declares itself idle on the request ring nor arms a notification on the completion ring, so the process never has to enter the kernel to be heard. Revoking a grant does not free the CPU at once; its passes first give each polled ring one ordinary turn (`stopPolling`), which declares idle and rechecks the producer cursor, and only then is the CPU released. A port whose turn fails leaves the directory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.5 rule 2 requires continuous consumption for a process with a dedicated polling CPU and gives admission to the `Power` resource's policy, but defines neither the bookkeeping nor the interface between the two packages; IP-017 supplied only a single turn. Without the busy state an empty polled turn would raise the idle flag, the process would see it and call `Port.enter` for every burst, and the dedicated CPU would save nothing. Handing rings back through an ordinary turn closes the window in which a submission published during polling would have no consumer and no notification. One CPU per process keeps a ring's kernel endpoint single-threaded, which the ring protocol requires. The pass budget bounds the time between the loop's preemption points; all directory operations are constant time (`RingPollDirectoryTests.testOperationsDoNotGrowWithTheNumberOfProcessesAndPorts`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1783, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
