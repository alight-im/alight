import DocKit

/// DocKit conversion of `DV-162` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-162 — HardwareRemovalExecution serializes the driver calls of one hardware-removal plan.", path: "tarwin/decisions/dv/dv-162-hardwareremovalexecution-serializes-the-driver-calls-of-76c052e3")
enum DecisionDV162HardwareremovalexecutionSerializesTheDriverCallsOf76C052E3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HardwareRemovalExecution` serializes the driver calls of one hardware-removal plan. At most one call is outstanding inside that subtree; the execution itself mints nonzero monotonically increasing generations, `start` is idempotent while a call is alive, and only the exact outstanding generation completes a step. A retry is only for a transport-lost call and receives a fresh generation so a late answer to the earlier attempt is stale rather than ambiguous; foreign answers are inert. A driver-visible failure is recorded with the exact node, operation and bounded `DriverError`, then the mandatory prepare/stop sequence proceeds because removal has no cancel or unprepare edge. Empty and finished scripts mint no work, completed work is counted exactly, and independent subtree executions may run concurrently without sharing tokens. Driver-call transport, process death after a failed stop, kernel removal completion, registry application timing and interleaving policy across independent removals remain manager-shell obligations.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit section 8.7 fixes the two-phase leaf-to-root prepare/stop script but not the asynchronous ownership of its driver calls. Without execution-owned generations a retried transport attempt could make two answers ambiguous, while concurrent calls inside one subtree could reverse the mandated quiesce ordering. Failure cannot veto removal without leaving part of the provider plane permanently quiesced or served, so exact bounded failure evidence is the correct terminal ownership while the shell retains process-death and registry policy. Tests: `DeviceKitAuthorityPackageRemoval` removal-execution sequencing, stale/foreign-answer, exact-failure and bounded-diagnostic cases.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 66, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
