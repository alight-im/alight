import DocKit

/// DocKit conversion of `ST-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-038 — TRFS namespace protected-object membership is a composition-pinned immutable…", path: "tarwin/decisions/st/st-038-trfs-namespace-protected-object-membership-is-a-cb5560cf")
enum DecisionST038TrfsNamespaceProtectedObjectMembershipIsCB5560CF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS namespace protected-object membership is a composition-pinned immutable object-number table whose capacity is chosen with the namespace, plus the unconditionally protected volume root object 1. Namespace path admission records only component count plus first-component extent rather than materializing a component array. Zero is invalid in the pinned table; duplicates are harmless but waste composition memory.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §8.2 requires kernel collections that never allocate implicitly. Protected-object membership and path admission are admission-time facts, not unbounded namespace data. Borrowing pinned composition storage removes heap/set behavior without imposing a spec-absent global object limit; making object 1 implicit preserves the non-optional rule that deleting or displacing the volume root is never valid.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1545, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
