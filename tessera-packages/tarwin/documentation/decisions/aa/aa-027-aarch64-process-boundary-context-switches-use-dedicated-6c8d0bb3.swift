import DocKit

/// DocKit conversion of `AA-027` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-027 — aarch64 process-boundary context switches use dedicated save/restore entry points that…", path: "tarwin/decisions/aa/aa-027-aarch64-process-boundary-context-switches-use-dedicated-6c8d0bb3")
enum DecisionAA027Aarch64ProcessBoundaryContextSwitchesUse6C8D0BB3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        aarch64 process-boundary context switches use dedicated save/restore entry points that execute one final SB/ISB pair after the complete incoming machine context has been installed and immediately before `ret`. The scheduler selects them through exact job-object identity: zero or unknown identity fails closed as a boundary, while equal nonzero identities share a job and use the ordinary switch. "Share a job" means the same job object rather than any common ancestor, because every process otherwise shares the root job.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 requires a process-to-process branch-prediction barrier but does not define where it enters the existing two-part root/context switch or what sharing means. Putting the barrier after register, vector and shadow-stack restoration leaves no architected instruction window in which the old prediction context can influence post-switch execution; carrying it as a mode bit in one implementation avoids duplicating the large state restoration and making the ordinary and mitigated forms diverge. Exact same-job identity is the only non-vacuous reading consistent with the mitigation's purpose.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1487, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
