import DocKit

/// DocKit conversion of `EX-191` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-191 — Object operations whose type and rights both decide their outcome resolve the object…", path: "tarwin/decisions/ex/ex-191-object-operations-whose-type-and-rights-both-decide-d71b9528")
enum DecisionEX191ObjectOperationsWhoseTypeAndRightsD71B9528 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Object operations whose type and rights both decide their outcome resolve the object type and rights in one handle-table publication through `KernelCallContext.withTypedObject`; they never use a type-only lookup followed by a rights lookup. The type check still precedes the rights check inside that one publication.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §9.3 makes a handle's generation the exact object publication and requires type and rights checks before acting. Two lookups can straddle another thread's close and reuse of the slot, splicing the type check of the old object onto an operation on its successor. Type-before-rights is an error-ordering rule, not permission to resolve twice.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 981, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
