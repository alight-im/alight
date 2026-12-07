import DocKit

/// DocKit conversion of `PW-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-044 — A dedicated polling CPU (§10.5 rule 2) is an allowance: one process per CPU and one CPU…", path: "tarwin/decisions/pw/pw-044-a-dedicated-polling-cpu-10-5-rule-2-a8292671")
enum DecisionPW044ADedicatedPollingCpu105A8292671 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A dedicated polling CPU (§10.5 rule 2) is an allowance: one process per CPU and one CPU per process, recorded in one caller-pinned slot per CPU with a hash chain by process, so allowing, withdrawing, a process exit, a CPU going offline and the question `allowsDedicatedPolling(process:cpu:)` are constant-time. The allowance is given only when the caller states the process is a system service; an allowance for a different CPU or a taken CPU is refused, never moved. Tarwin-ipc asks the question through `DedicatedPollingPolicy`, a view over the pinned policy.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §10.5 says "system services only, through the `Power` resource's policy" and nothing about how many CPUs or processes. `RingPollDirectory` (IP-017) already holds one process per CPU, and a second CPU for one process would let a service take every CPU of a cluster out of idle. Whether a process is a system service is a fact of its image profile, which the composition knows and this package does not.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1828, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
