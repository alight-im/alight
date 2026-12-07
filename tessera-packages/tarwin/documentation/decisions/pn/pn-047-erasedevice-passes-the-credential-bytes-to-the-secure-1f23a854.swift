import DocKit

/// DocKit conversion of `PN-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-047 — eraseDevice passes the credential bytes to the secure element and nowhere else, records…", path: "tarwin/decisions/pn/pn-047-erasedevice-passes-the-credential-bytes-to-the-secure-1f23a854")
enum DecisionPN047ErasedevicePassesTheCredentialBytesTo1F23A854 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `eraseDevice` passes the credential bytes to the secure element and nowhere else, records its verdict in the session, and runs the session's steps in order. A step the device reports failed stops the erase at that step with the session still mid-erase (nothing else runs, PN-023); `continueErase` retries from it. An erase cut by a reset is not resumed: the session is gone, and the erase is started again from the credential check, which an erase that got as far as removing the enrollment passes with no credential enrolled.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 "after confirming the user's credential". Steps are idempotent (PN-023), so retrying the failed one is safe, and keys are destroyed first, so a stopped erase never leaves readable user data.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2811, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
