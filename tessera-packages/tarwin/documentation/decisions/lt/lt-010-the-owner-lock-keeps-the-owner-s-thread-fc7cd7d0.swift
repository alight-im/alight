import DocKit

/// DocKit conversion of `LT-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-010 — The owner lock keeps the owner's thread id in bits 0–30 and the waiters flag in bit 31…", path: "tarwin/decisions/lt/lt-010-the-owner-lock-keeps-the-owner-s-thread-fc7cd7d0")
enum DecisionLT010TheOwnerLockKeepsTheOwnerFC7CD7D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The owner lock keeps the owner's thread id in bits 0–30 and the waiters flag in bit 31 (SY-003), takes and releases the word with no system call when uncontended, refuses re-entry by the owner and release by a non-owner with BadState, and after sleeping takes the word with the waiters flag kept.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 priority inheritance needs the owner readable from the word; keeping the flag after a sleep is what guarantees the next sleeper is woken by this owner's release.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2182, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
