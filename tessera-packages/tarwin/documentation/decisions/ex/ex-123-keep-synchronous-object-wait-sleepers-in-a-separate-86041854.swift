import DocKit

/// DocKit conversion of `EX-123` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-123 — Keep synchronous Object.wait sleepers in a separate AddressQueue instance keyed by the…", path: "tarwin/decisions/ex/ex-123-keep-synchronous-object-wait-sleepers-in-a-separate-86041854")
enum DecisionEX123KeepSynchronousObjectWaitSleepersIn86041854 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Keep synchronous Object.wait sleepers in a separate AddressQueue instance keyed by the never-reused object KOID at offset zero, with the exact requested signal mask in each sleeper. Signal publication wakes only masks intersecting the new word; arming is level-triggered and an unrelated or concurrent signal change never becomes BadState.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 15.2 specifies physical-page hashing for Sync.wait addresses, while section 9.6 requires ordered object waiting without defining a key or race rule. KOIDs are unique for the boot and object waits are level-triggered, so a separate exact-mask domain avoids collisions with user memory and prevents irrelevant signal transitions from falsifying the wait.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 913, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
