import DocKit

/// DocKit conversion of `SY-003` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SY-003 — The 32-bit PI wait word stores the owner thread identifier in bits 0...30 and the waiters flag in bit 31.", path: "tarwin/decisions/sy/sy-003-the-32-bit-pi-wait-word-stores-the-a7776aa3")
enum DecisionSY003The32BitPiWaitWordA7776AA3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The 32-bit PI wait word stores the owner thread identifier in bits 0...30 and the waiters flag in bit 31. A nonzero owner passed to address-wait arming must equal the owner bits of the live word; owner zero remains an ordinary non-PI wait.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §15.2 specifies the word shape but not bit assignment. Putting the flag above the owner field is the natural read of owner-in-low-bits and lets ownership survive before the first waiter sets the flag. Binding the checked live word prevents a caller from donating another thread's priority to an arbitrary owner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 654, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
