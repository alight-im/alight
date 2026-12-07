import DocKit

/// DocKit conversion of `BO-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-006 — Validate the x64 kernel-entry CPU invariant from explicit per-processor start-state…", path: "tarwin/decisions/bo/bo-006-validate-the-x64-kernel-entry-cpu-invariant-from-e78c25eb")
enum DecisionBO006ValidateTheX64KernelEntryCpuE78C25EB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the x64 kernel-entry CPU invariant from explicit per-processor start-state evidence: the boot processor must be running and every other firmware-enabled processor must be not started, with duplicate or malformed inventory and unavailable evidence failing closed. Because x64 has no architectural firmware query for wait-for-SIPI state, the architecture boot layer must derive the input from its authoritative INIT-SIPI-SIPI or ACPI multiprocessor-wakeup control path rather than cached mutable memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §6.6 requires x64 application processors not to be started at kernel entry but does not define a query mechanism. A validator over fresh architecture-supplied start-state evidence is the narrowest portable boundary: it enforces the complete inventory invariant without inventing a firmware encoding or pretending that a cached memory byte is hardware evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1009, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
