import DocKit

/// DocKit conversion of `SE-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-036 — Kernel key objects are non-copyable Swift values because key state is authority.", path: "tarwin/decisions/se/se-036-kernel-key-objects-are-non-copyable-swift-values-0f4b4ae5")
enum DecisionSE036KernelKeyObjectsAreNonCopyable0F4B4AE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Kernel key objects are non-copyable Swift values because key state is authority. Wrappers own or borrow exactly one object and expose backend operations on its opaque reference; they never return or copy the object itself. In particular, a filesystem volume key runs an operation only after exact mount-identity comparison and delegates retirement to its unique owned object.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §25.6 requires key objects, sealing, retirement and no key-material export but does not choose the language-level ownership representation. A copyable value would duplicate lock/seal/retirement state, so retiring or locking one duplicate could leave another duplicate authorized for the same backend reference. Non-copyability makes that invalid state unrepresentable while preserving callbacks as the backend boundary and never exposing key bytes.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1564, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
