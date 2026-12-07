import DocKit

/// DocKit conversion of `ST-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-016 — A namespace lookup with followLinks: false returns a terminal symbolic link's own Node…", path: "tarwin/decisions/st/st-016-a-namespace-lookup-with-followlinks-false-returns-a-1e3f1d28")
enum DecisionST016ANamespaceLookupWithFollowlinksFalse1E3F1D28 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A namespace lookup with `followLinks: false` returns a terminal symbolic link's own Node; only an interior link remains NotDirectory because the path is attempting descent through it. Following remains the default and keeps the ST-008 Traverse requirement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS requires rename, unlink and `readLink` to act on the link rather than its target, but the resolver previously had no way to name an existing link after remount without expanding it. Terminal-no-follow is the standard capability-preserving interpretation: it grants authority only to the link object already named inside the starting Node, never to the target, so it cannot escape or widen the namespace capability.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1374, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
