import DocKit

/// DocKit conversion of `PN-049` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-049 — restoreSlot runs tarwin-update's train-based restoration (UP-036) under the recovery…", path: "tarwin/decisions/pn/pn-049-restoreslot-runs-tarwin-update-s-train-based-restoration-7c54c250")
enum DecisionPN049RestoreslotRunsTarwinUpdateSTrain7C54C250 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `restoreSlot` runs `tarwin-update`'s train-based restoration (UP-036) under the recovery session and is reported to it as a reinstallation, so it also ends an erased device's wait for one. It is refused while an erase is unfinished, before anything is fetched. Nothing on the device is written until the staged train is whole, authenticated and for the slot asked for: an incomplete download is refused, a source that stops returns the artifact and offset reached and the same call continues from there, and a download that holds or has begun the other slot's train is refused as the wrong slot before any read or write (`TrainDownload.restart` makes it fetch this slot's). Unreadable slot state is rebuilt, as for a reinstallation (PN-046), only after those checks. The result says what was rewritten (system image, boot set) and whether slot state was rebuilt. The session is told the boot-set evidence of the staged boot set the restoration verified.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §30.3 lists "repair or reinstall slots"; a slot whose image is damaged cannot be repaired in place, and fetching its own train is a reinstallation of what it already ran, so the session's reinstall rules apply. Writing slot state for a train that then proves wrong or partial would leave a device with less than it had.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2813, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
