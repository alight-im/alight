import DocKit

/// DocKit conversion of `AX-026` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-026 — An x64 switch between threads whose processes do not share the same nonzero job object…", path: "tarwin/decisions/ax/ax-026-an-x64-switch-between-threads-whose-processes-do-b4cb0c58")
enum DecisionAX026AnX64SwitchBetweenThreadsWhoseB4CB0C58 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        An x64 switch between threads whose processes do not share the same nonzero job object uses a dedicated context-switch entry that writes IA32_PRED_CMD.IBPB before tail-entering the unchanged ordinary switch. CPUID discovery records IBPB availability from either the Intel CPUID.7.0:EDX enumeration or the AMD CPUID.80000008:EBX enumeration; the stage-0 snapshot therefore includes the 80000008 row, with an unavailable leaf represented as zero. If a required boundary lacks IBPB evidence, the architecture composition fails closed without switching rather than executing an architecturally undefined MSR write.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.8 requires a branch-predictor barrier between processes that do not share a job, while x86 enumerates the mechanism through vendor-specific CPUID bits. Performing the write in the same privileged assembly primitive as the register transition avoids a gap in which composition could accidentally use the ordinary switch, and tail-entering the ordinary primitive prevents divergent context restoration. Job identity and vulnerability policy cannot be known by assembly, so fail-closed composition evidence is the narrow boundary until the machine's model table proves a barrier unnecessary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1518, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
