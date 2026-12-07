import DocKit

/// DocKit conversion of `PN-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-022 — Repair re-verifies a slot's existing boot set and system image and, if intact, makes…", path: "tarwin/decisions/pn/pn-022-repair-re-verifies-a-slot-s-existing-boot-85890513")
enum DecisionPN022RepairReVerifiesASlotS85890513 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Repair re-verifies a slot's existing boot set and system image and, if intact, makes the slot unconfirmed with the initial tries of §6.5; it rewrites nothing. Reinstall does the same for newly written contents. Both refuse a boot set with an invalid signature, for another target, or below the anti-rollback counter, and treat an unreadable counter as a refusal.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.5 rollback protection must hold in recovery too, or recovery would be the downgrade path. A repaired slot has to prove itself again through the normal tries mechanism.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2786, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
