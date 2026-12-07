import DocKit

/// DocKit conversion of `PN-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-050 — \"Both slots\" is one operation, recoverSlots, resumable through a DeviceRecovery value.", path: "tarwin/decisions/pn/pn-050-both-slots-is-one-operation-recoverslots-resumable-through-876bb073")
enum DecisionPN050BothSlotsIsOneOperationRecoverslots876BB073 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        "Both slots" is one operation, `recoverSlots`, resumable through a `DeviceRecovery` value. Order: the slot protected slot state names active is recovered last (slot A when the state is unreadable or malformed), so it is the slot `tarboot` selects next and the other is its fallback. Per slot: `repairSlot` first; a slot it refuses for what the slot holds is restored from its train with `restoreSlot(repair: true)`; a slot whose repair could not write slot state is not restored. One slot's failure does not stop the other's recovery, and the result gives each slot's outcome (repaired, restored and what was rewritten, or the repair's and the restoration's refusals) and the slot that boots next. Trains come from a `SlotTrainSource`, which answers `TrainTransport`'s read for a named slot; the one `TrainDownload` is restarted before each slot's fetch. A slot's outcome, once reached, is kept: a continued recovery neither scrubs nor writes that slot again.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 says "both slots" and names no order or policy; until now each operation took one slot and the order was left to a recovery program that does not exist. Recovery should not change which system the user gets when both can be recovered, and should leave a fallback whenever it can (§6.5). Repair in place needs no train and writes nothing but slot state, so it is tried first; restoring with `repair` set writes only what the slot has lost. A device with one recoverable slot is better booted than held in recovery. The staging memory is sized for one train, so trains are fetched one at a time; without the kept outcomes a source that stops often would cost a whole-image scrub per stop.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2814, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
