import DocKit

/// DocKit conversion of `LD-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-022 — Validate note 3 grants as a subset of an independently authorized canonical entitlement…", path: "tarwin/decisions/ld/ld-022-validate-note-3-grants-as-a-subset-of-b60eb152")
enum DecisionLD022ValidateNote3GrantsAsAB60EB152 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate note 3 grants as a subset of an independently authorized canonical entitlement array before signing-candidate admission completes. Both arrays use IMAGE-WIRE's exact RFC 8785 encoding; malformed or noncanonical policy rejects even an empty grant list, and policy storage must be disjoint from the image.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        IMAGE-WIRE requires a signed image's grants not to exceed what policy authorizes but does not define device policy storage. Passing the authorized maximum in the same canonical encoding preserves exact decoded byte names without inventing a policy wire format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 880, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
