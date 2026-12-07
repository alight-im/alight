import DocKit

/// DocKit conversion of `AA-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-011 — User GCSPR_EL0 is part of every aarch64 trap frame when the per-CPU machine-wide…", path: "tarwin/decisions/aa/aa-011-user-gcspr-el0-is-part-of-every-aarch64-8de55ab9")
enum DecisionAA011UserGcsprEl0IsPartOf8DE55AB9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User GCSPR_EL0 is part of every aarch64 trap frame when the per-CPU machine-wide FEAT_GCS gate is published, zero-filled when it is not, and restored through the same gate on exception and first-user returns. A lower-EL return with a zero pointer is fatal composition state; same-EL frames may restore the reset value captured before the first user thread. First-entry state accepts the typeful `ArmInitialControlStack` and rejects one belonging to another root.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 11.3 and 18.4 make user control-flow state part of the interrupted context, while FEAT_GCS is optional under §5.1. A published machine-wide gate is the narrowest safe distinction because the architected register does not exist before the feature; requiring nonzero lower-EL state prevents a composition error from silently entering a process without its proved backward-edge protection.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1468, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
