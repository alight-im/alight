import DocKit

/// DocKit conversion of `PN-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-074 — BootDiagnosticSource exports a kernel dump only after validateKernelDumpEvidence proves…", path: "tarwin/decisions/pn/pn-074-bootdiagnosticsource-exports-a-kernel-dump-only-after-06e9a5a8")
enum DecisionPN074BootdiagnosticsourceExportsAKernelDumpOnly06E9A5A8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `BootDiagnosticSource` exports a kernel dump only after `validateKernelDumpEvidence` proves the committed header, extent table and every payload byte whole, and exports exactly the committed image length rather than the byte count of the partition-like `DiagnosticBytes` source. Corrupt, torn or unreadable dumps are absent evidence and reads stop at the validated image end.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-128 made host inspection exact, but recovery export still trusted `kernelDump.byteCount()` as artifact size: a partial dump, altered payload or trailing partition blocks could be archived as boot-failure evidence. Applying the format owner's streaming proof at the recovery boundary gives the exported artifact the same evidence rule as the panic record without requiring allocation in the recovery kernel.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 34, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
