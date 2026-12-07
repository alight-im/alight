import DocKit

/// DocKit conversion of `PW-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-006 — Network wake patterns are exact fixed inline matches of at most 128 bytes with a byte…", path: "tarwin/decisions/pw/pw-006-network-wake-patterns-are-exact-fixed-inline-matches-b73dddcb")
enum DecisionPW006NetworkWakePatternsAreExactFixedB73DDDCB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Network wake patterns are exact fixed inline matches of at most 128 bytes with a byte mask and nonnegative packet offset. A pattern with no significant mask bits, mismatched lengths, an empty payload or more than 128 bytes is not representable. A packet shorter than the whole masked extent never matches; bytes outside the mask are ignored.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §26.2 requires registered network wake patterns but not their shape or bound. Interrupt-path matching must be allocation-free and independent of packet length or registration history; a 128-byte prefix covers the link/network/transport headers used for wake filtering without making the IRQ path variable-length parsing or heap traversal. Rejecting truncated extents prevents a prefix of the pattern from becoming a broader match than the service registered.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1100, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
