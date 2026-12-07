import DocKit

/// DocKit conversion of `PR-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-010 — The authenticated manifest carries the exact nonzero 64-bit hook identifier of the hook…", path: "tarwin/decisions/pr/pr-010-the-authenticated-manifest-carries-the-exact-nonzero-64-a905d925")
enum DecisionPR010TheAuthenticatedManifestCarriesTheExactA905D925 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The authenticated manifest carries the exact nonzero 64-bit hook identifier of the hook point in addition to the hook family. Attachment compares that signed identifier with the hook token before verification or pinning, so a probe signed for one tracepoint, function, event or filter cannot be attached to another point of the same family. Hook identifiers are train-private kernel assignments and are not stable ABI.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 27.4 requires the signed probe's declared hook to match attachment, but a family value such as `entry` or `tracepoint` alone cannot distinguish two different hook points. The manifest format is train-private, so an exact kernel-assigned hook identifier can be signed without creating compatibility surface. Rejecting a mismatch before verification prevents the verifier callback from being asked to pin an image that is already known to be for the wrong hook.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 341, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
