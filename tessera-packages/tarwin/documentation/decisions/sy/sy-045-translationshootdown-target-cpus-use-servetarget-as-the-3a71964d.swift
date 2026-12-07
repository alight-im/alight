import DocKit

/// DocKit conversion of `SY-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-045 — TranslationShootdown target CPUs use serveTarget as the package-boundary remote half of the rendezvous.", path: "tarwin/decisions/sy/sy-045-translationshootdown-target-cpus-use-servetarget-as-the-3a71964d")
enum DecisionSY045TranslationshootdownTargetCpusUseServetargetAs3A71964D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TranslationShootdown` target CPUs use `serveTarget` as the package-boundary remote half of the rendezvous. Service samples the exact owed mailbox ticket rather than the coordinator's active word — IPI delivery can legitimately run before that word admits pollers — performs the local architecture invalidation before acknowledgment, and leaves an invalidation refusal unacknowledged. A synchronous broadcast invalidation publishes completion into every captured target mailbox because its contract already is evidence for those CPUs. Mailbox acknowledgment requires the newest exact ticket, and a post-acknowledgment request read makes a generation superseded during service explicit uncertainty rather than retry evidence. The interrupt-safe form masks across sampling, invalidation and acknowledgment.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        SY-036 established machine completion evidence, but the receiver half remained a documented sequence every IPI handler had to reproduce correctly. A handler that acknowledged before invalidating, treated an architecture refusal as completion, or let an abandoned ticket satisfy its retry could make backing look reusable while a CPU still held the translation. The package boundary service makes the ordering structural, keeps retry uncertainty explicit and costs one indexed mailbox access plus the architecture operation rather than a scan of the target list or unrelated CPUs. Tests: `TranslationShootdownTests` target-service acknowledgment, no-request, refusal, interrupt ordering and supersession cases; benchmark: `testSparseTargetShootdownBenchmarkAtPhysicalCPUScale` now executes the target service inside delivery.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 146, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
