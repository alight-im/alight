import DocKit

/// DocKit conversion of `OB-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-060 — The page-fault, interrupt, fence-signal and security-audit sites are adapters over the…", path: "tarwin/decisions/ob/ob-060-the-page-fault-interrupt-fence-signal-and-security-def1cc33")
enum DecisionOB060ThePageFaultInterruptFenceSignalDEF1CC33 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The page-fault, interrupt, fence-signal and security-audit sites are adapters over the values those paths already hold (`TarwinObserveSites/KernelPathSites.swift`). A page fault is reported from the decoded `PageFault` whatever its outcome, and its user flag is true only for `origin == .user`: a kernel access made for a user-copy routine is a kernel-mode fault. An interrupt is a bracket: entry record, handler, exit record. A fence signal is reported only when the signal answered `.ready`, with the fence's KOID and the timeline value signalled. Audit events carry one result word, `KernelAuditResult` (allowed 0, denied 1, limit 2, invalid 3): handle creation is audited from `HandleMutation` or `MoveInstallResult`, refusals included, with the rights asked for as the right; `auditEntitlementCheck` performs the check against the process's `KernelEntitlements` and audits it with the entitlement's kernel number as the right; process creation is audited with the creator as the process, the new process's KOID as the object and the job's KOID as the right.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 27.3 and 28.2 name the events, not the words a probe or a trace reader gets; taking the other packages' own values keeps a site to one call and keeps the mapping in one place. Auditing refusals is what an audit hook is for: a denied handle duplication or entitlement is the event a security probe most wants. Performing the entitlement check inside the audit function means a check cannot be made unaudited by forgetting the second call.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 450, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
