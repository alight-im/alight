import DocKit

/// DocKit conversion of `AH-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-050 — HostedUserCopy has the bulk members of UserCopyPrimitive (loadUserBytes(from:into:)…", path: "tarwin/decisions/ah/ah-050-hostedusercopy-has-the-bulk-members-of-usercopyprimitive-f1fa133d")
enum DecisionAH050HostedusercopyHasTheBulkMembersOfF1FA133D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedUserCopy` has the bulk members of `UserCopyPrimitive` (`loadUserBytes(from:into:)`, `storeUserBytes(_:to:)`; section 10.3: "through the architecture copy routines"), one pass a page at a time. A refused `storeUserBytes` has written the pages before the one it stopped at; `copyOut` remains the store that checks every page first and writes nothing when refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The boundary allows a failed bulk store to have written a prefix, and the hardware ports' copy routines do; a hosted store that wrote nothing would let a kernel path that relies on it pass on the host and fail on hardware. Without the members the hosted port took the boundary's word-at-a-time fallback, about 160 times the cost for a page (`testBulkUserCopyDoesNotGrowWithMappedPages`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2058, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
