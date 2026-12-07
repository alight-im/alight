import DocKit

/// DocKit conversion of `TS-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-049 — User shadow-stack ownership is a typeful UserShadowStackProof carried by thread…", path: "tarwin/decisions/ts/ts-049-user-shadow-stack-ownership-is-a-typeful-c099ef45")
enum DecisionTS049UserShadowStackOwnershipIsAC099EF45 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        User shadow-stack ownership is a typeful `UserShadowStackProof` carried by thread creation, first-entry frames and machine-context restore. Proof construction requires nonzero storage private to the thread plus guards below and above; thread creation also checks exact section 11.3 sizing. Process-launch first-entry composition passes the main thread's exact proof rather than treating an architecture active bit as proof of ownership or guarding.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 11.2 and 11.3 require private guarded shadow/control-stack installation but do not define a proof representation. An active bit alone cannot distinguish private guarded thread storage from shared or unprotected storage; carrying the validated proof preserves the ownership boundary without inventing an address layout.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 875, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
