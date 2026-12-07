import DocKit

/// DocKit conversion of `HK-002` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HK-002 — Hosted memory pressure uses the dispatch-delivered host level as the complete recovery input.", path: "tarwin/decisions/hk/hk-002-hosted-memory-pressure-uses-the-dispatch-delivered-host-fa387a39")
enum DecisionHK002HostedMemoryPressureUsesTheDispatchFA387A39 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Hosted memory pressure uses the dispatch-delivered host level as the complete recovery input. Each Warning or Critical notification is serialized onto the kernel worker, signals eligible non-system-critical processes in effective job-band order, and performs one bounded oldest-first purge/file-cache reclaim pass. Because the host exposes no byte-valued free-memory level or synchronous recovery acknowledgment, a Critical notification is treated as still unrecovered after that pass and terminates at most one lowest-band largest-footprint victim per notification; repeated Critical notifications repeat the selection. Normal only updates kernel pressure state. Linux has no portable host source, so injection enters the same serialized seam. The kernel records the latest notice per process as the lifecycle-service handoff, while user-space `memoryPressure` delivery and job band placement remain launcher/lifecycle composition rather than kernel-invented state.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TarwinHosted §7 makes host pressure the pressure signal, while Tarwin §13.10 describes threshold-based escalation. No hosted byte-level threshold exists, so fabricating one would be wrong; fail-closed escalation only after the complete Tarwin-controlled reclaim pass is the narrowest enforceable boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 862, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
