import DocKit

/// DocKit conversion of `SE-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-018 — A process-initiated protection change is never an executable-memory producer.", path: "tarwin/decisions/se/se-018-a-process-initiated-protection-change-is-never-an-c78ebfc9")
enum DecisionSE018AProcessInitiatedProtectionChangeIsC78EBFC9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A process-initiated protection change is never an executable-memory producer. It may narrow or rearrange data permissions subject to memory-object rights, but it may never add execute authority even when the caller presents loader or compile-service provenance, and it may never add write authority to a currently executable user mapping. Removing write or execute authority is permitted when the resulting page-role mapping remains valid.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.4 says only the loader, hypervisor and compile-service-sealed memory objects produce executable mappings and that a process can never make writable memory executable or executable memory writable. Treating a protection change as a producer would recreate the forbidden transition behind an authorization check; requiring the running mapping to remain within the protected page-role rules preserves the same invariant for narrowing changes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 516, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
