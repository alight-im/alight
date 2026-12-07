import DocKit

/// DocKit conversion of `DV-053` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-053 — Family-client recovery uses a strictly newer endpoint generation for every replacement…", path: "tarwin/decisions/dv/dv-053-family-client-recovery-uses-a-strictly-newer-endpoint-f6dab560")
enum DecisionDV053FamilyClientRecoveryUsesAStrictlyF6DAB560 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Family-client recovery uses a strictly newer endpoint generation for every replacement and restores a captured ordered inventory of stream formats, open handles and subscriptions before normal data flow resumes. Application mutations are serialized behind recovery so the inventory cannot go stale. Every connect or restore step is idempotent: an uncertain answer retries exactly that step, while a definite refusal is a driver transparency failure that requests replacement of the new instance rather than an application-visible error. A later failure discards all progress and replays from the first step under the next generation. Only after every state step succeeds does each affected stream receive exactly one `OVERRUN`, in ascending stream-identifier order, and only then does the session resume. A stream that can carry data must have an explicit stream-format recovery step (even when the family's format is static and the step is a no-op), and the inventory has no independent cardinality cap because its entries are already admitted session objects bounded by family and job policy. Device removal is the sole terminal application-visible failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        DeviceKit §8.5.3 requires reconnection, session restoration and gap reporting without making driver failure visible to applications, but does not define endpoint identity, ordering, uncertain transport answers, repeated failure or recovery-inventory mutation. Generation binding is necessary because asynchronous answers from a killed process otherwise can be consumed by its replacement; exact-step retry and restart-on-refusal are the only behaviors that neither duplicate side effects nor violate the transparency requirement. Emitting the gap after restoration but before resume prevents recovered data from being mistaken for continuous stream data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1161, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
