import DocKit

/// DocKit conversion of `KC-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "KC-011 — Debug lock-order validation is a fixed-storage directed graph in kcore: nonzero…", path: "tarwin/decisions/kc/kc-011-debug-lock-order-validation-is-a-fixed-storage-e5187e55")
enum DecisionKC011DebugLockOrderValidationIsAE5187E55 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Debug lock-order validation is a fixed-storage directed graph in kcore: nonzero caller-chosen lock-class identities are interned in at most 256 slots, each execution context carries at most 64 currently held classes inline, and acquiring a class inserts one edge from every held class to it. Before insertion the validator rejects the acquisition when the new class already reaches any held class, including transitively. Edges are never removed during a boot; release only removes the class from that execution context, and out-of-order release is legal. The graph is synchronization-independent state: debug composition serializes one domain and calls acquisition validation before the primitive can block.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.1 requires debug images to record lock-class acquisition order and panic on a cycle but does not define representation or context ownership. A monotone graph is the smallest exact witness because releasing a lock does not erase an ordering that can participate in a later deadlock; fixed inline tables satisfy §8.2's no-implicit-allocation rule and make capacity failure explicit. Validation must precede blocking or the debug kernel can enter the deadlock it exists to diagnose, while serialization is composition policy because kcore must not hide a second lock-ordering domain inside the validator itself.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1494, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
