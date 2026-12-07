import DocKit

/// DocKit conversion of `PN-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-011 — The reboot after a panic is always a reset through firmware and tarboot, never a soft…", path: "tarwin/decisions/pn/pn-011-the-reboot-after-a-panic-is-always-a-b4803e7d")
enum DecisionPN011TheRebootAfterAPanicIsB4803E7D {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The reboot after a panic is always a reset through firmware and `tarboot`, never a soft reboot.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.5: `tarboot` decrements the tries of an unconfirmed slot before booting it. Only a pass through `tarboot` makes "repeated panics on an unconfirmed slot exhaust its tries and fall back" true.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2775, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
