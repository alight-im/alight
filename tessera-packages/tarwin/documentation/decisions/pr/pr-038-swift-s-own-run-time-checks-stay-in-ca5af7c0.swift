import DocKit

/// DocKit conversion of `PR-038` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-038 — Swift's own run-time checks stay in a probe: an overflow or precondition failure ends…", path: "tarwin/decisions/pr/pr-038-swift-s-own-run-time-checks-stay-in-ca5af7c0")
enum DecisionPR038SwiftSOwnRunTimeChecksCA5AF7C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Swift's own run-time checks stay in a probe: an overflow or precondition failure ends in a trap instruction, which the verifier accepts. The kernel treats a trap raised inside a probe image as a failed hit of that probe (PR-034), never as a kernel fault. The stack slots of the deepest call chain are bounded at 4096 bytes.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Removing the checks would make arithmetic wrap silently, and proving every one of them unreachable would refuse ordinary Swift. A trap is bounded, touches no memory and already has a fail-closed meaning at a hook.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 371, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
