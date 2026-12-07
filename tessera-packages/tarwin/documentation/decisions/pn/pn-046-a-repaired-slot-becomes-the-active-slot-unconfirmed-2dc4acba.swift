import DocKit

/// DocKit conversion of `PN-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-046 — A repaired slot becomes the active slot, unconfirmed, with a full set of tries.", path: "tarwin/decisions/pn/pn-046-a-repaired-slot-becomes-the-active-slot-unconfirmed-2dc4acba")
enum DecisionPN046ARepairedSlotBecomesTheActive2DC4ACBA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A repaired slot becomes the active slot, unconfirmed, with a full set of tries. Protected slot state that reads well keeps the other slot's state, so an earlier repaired or still-good slot remains the fallback. State that cannot be read or is malformed (an active slot that does not exist, more tries than a slot can have) is written anew: by repair with the other slot out of the boot order, by reinstall with both out before the reinstallation builds on it. Every write is read back; a write that does not read back as written is reported as uncertain and the slot is not reported bootable.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.5: a slot is tried a bounded number of times until userspace confirms it. Unreadable slot state is itself a reason a device boots recovery every time, so recovery has to be able to replace it; replacing it with state that boots nothing unverified keeps the device in recovery until a slot has passed repair or reinstallation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2810, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
