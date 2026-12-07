import DocKit

/// DocKit conversion of `UP-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-028 — A train is published once for each slot.", path: "tarwin/decisions/up/up-028-a-train-is-published-once-for-each-slot-b6796f08")
enum DecisionUP028ATrainIsPublishedOnceForB6796F08 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A train is published once for each slot. The manifest is revision 3 and names, in the byte at offset 15, the slot (0 A, 1 B) its boot set and delta are for; `BootSetClaims` carries the slot the boot set's signed configuration names. A system accepts only the manifest for the slot it is not running from (`wrongSlot`, refused by the download before any payload byte is requested and by the installer before anything is written), and both the installer and soft reboot require the authenticated boot set to name that same slot (`bootSetMismatch`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §6.3's signed `boot.json` names the slot and `tarboot` refuses a release boot set in any other slot (BO-019), consuming the slot's try (BO-022). Under revision 2 a train carried one boot set and the installer wrote it to whichever slot was inactive, so on half of all devices the new train could never boot and silently fell back. The slot is in the signed manifest rather than chosen by the transport so that a source cannot hand a device the other slot's objects and have them installed. One manifest for each slot, rather than one manifest naming both sets, keeps the record fixed-size and lets a device fetch only what it will use.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2114, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
