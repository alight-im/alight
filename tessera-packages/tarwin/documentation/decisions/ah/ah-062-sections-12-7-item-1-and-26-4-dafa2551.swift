import DocKit

/// DocKit conversion of `AH-062` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-062 — Sections 12.7 item 1 and 26.4 rule 1 have the kernel set and cap cluster frequencies…", path: "tarwin/decisions/ah/ah-062-sections-12-7-item-1-and-26-4-dafa2551")
enum DecisionAH062Sections127Item1AndDAFA2551 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Sections 12.7 item 1 and 26.4 rule 1 have the kernel set and cap cluster frequencies and do not say how a hosted machine takes the request a real CPU writes to its own register. `HostedMachine.installPerformanceControls` (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/PerformanceRequests.swift`) gives clusters request registers with a control value for each operating point and one of two coordinations, the two of tarwin-power's `FrequencyCoordination`: `anyCPU` is one register for the cluster, which any of its CPUs writes and which `requestFrequency` also writes; `everyCPU` is a register for each CPU, and the cluster runs at the highest request among its CPUs that execute (online and not stopped, parked or waiting), as hardware-coordinated domains do, so `requestFrequency` is refused there. A CPU's own register holds the value of the cluster's boot point when the CPU comes online and after an idle state that loses context, which makes a kernel that misses a write run the cluster faster than it meant to rather than slower; a shared register is the cluster's and is not lost with a CPU's context. With no CPU executing the cluster stays at its last point. A write is refused, changing nothing, off a CPU, for a value that names no point, and on a CPU whose firmware the test has made refuse (`setPerformanceRequestsRefused`); `HostedPerformanceRequestHardware.request(_:cpu:)` also refuses, and counts, a request for a CPU other than the caller. A cluster not described has no register. The registers are not stated by the firmware tree or the ACPI tables; a composition reads `performanceControls(cluster:)` and `performanceCoordination(cluster:)`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2070, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
