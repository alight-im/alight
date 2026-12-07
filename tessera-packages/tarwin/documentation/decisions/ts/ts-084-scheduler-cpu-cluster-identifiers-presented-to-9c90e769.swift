import DocKit

/// DocKit conversion of `TS-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-084 — Scheduler CPU cluster identifiers presented to SchedulerSMPCoordinator are normalized…", path: "tarwin/decisions/ts/ts-084-scheduler-cpu-cluster-identifiers-presented-to-9c90e769")
enum DecisionTS084SchedulerCpuClusterIdentifiersPresentedTo9C90E769 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Scheduler CPU cluster identifiers presented to `SchedulerSMPCoordinator` are normalized compactly at the platform composition boundary: for `c` non-empty clusters they must be exactly `0..<c`, never more than the logical CPU count or the section-32 ceiling of 4,096 CPUs. The coordinator builds fixed intrusive per-cluster CPU chains at initialization and uses them for frequency boost, work-interval demand, utilization measurement and periodic balancing, so each per-cluster operation visits exactly that cluster's members. Firmware cluster or frequency-domain labels are topology evidence and must be renumbered by the platform composer before constructing scheduler references.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 12.7 and 12.8 require per-cluster frequency selection and balancing but do not define cluster identity or membership indexing. Scanning every logical CPU for a small frequency domain made cost depend on unrelated clusters, violating Tarwin's performance rule. Compact kernel-owned identities are exact, bounded by the existing CPU limit, and avoid implicit allocation or attacker-influenced hash behavior; normalization belongs at the same platform boundary that already translates firmware topology into scheduler references.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1445, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
