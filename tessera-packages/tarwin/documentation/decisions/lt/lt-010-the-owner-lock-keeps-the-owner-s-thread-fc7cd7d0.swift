import DocKit

/// DocKit conversion of `LT-010` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "LT-010 — The owner lock keeps the owner's thread id in bits 0–30 and the waiters flag in bit 31…", path: "tarwin/decisions/lt/lt-010-the-owner-lock-keeps-the-owner-s-thread-fc7cd7d0")
enum DecisionLT010TheOwnerLockKeepsTheOwnerFC7CD7D0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        The owner lock keeps the owner's thread id in bits 0–30 and the waiters flag in bit 31 (SY-003), takes and releases the word with no system call when uncontended, refuses re-entry by the owner and release by a non-owner with BadState, and after sleeping takes the word with the waiters flag kept.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        §15.2 priority inheritance needs the owner readable from the word; keeping the flag after a sleep is what guarantees the next sleeper is woken by this owner's release.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2182, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
