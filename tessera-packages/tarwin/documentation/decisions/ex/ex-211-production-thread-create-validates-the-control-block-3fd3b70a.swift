import DocKit

/// DocKit conversion of `EX-211` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-211 — Production Thread.create validates the control-block geometry that register words…", path: "tarwin/decisions/ex/ex-211-production-thread-create-validates-the-control-block-3fd3b70a")
enum DecisionEX211ProductionThreadCreateValidatesTheControl3FD3B70A {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Production `Thread.create` validates the control-block geometry that register words decide before invoking the composition's memory proof: exact 64-byte alignment, overflow-free user-range containment of the stack, minimum guard and control block, and disjointness from the stack and minimum guard. The composition then proves only what needs its memory map: the stack is writable, the real guard is inaccessible and may be larger, and the whole 64-byte control block is readable and writable user data. Contexts without a user range use the widest representable range rather than skipping the arithmetic edges.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 11.3 makes invalid creation input `InvalidArgument`, but the machine boundary alone did not say which layer owned the exact geometry. Putting the register-decided half in the provider makes the refusal independent of each composition's map representation and prevents an unaligned or overlapping TCB from allocating thread resources first. Leaving access permission in the machine avoids inventing a second memory-map oracle, while the default preserves validation for test and hosted contexts that do not model a user range. The checks are fixed-word arithmetic, independent of process, thread or mapping population.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 255, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
