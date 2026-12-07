import DocKit

/// DocKit conversion of `PD-110` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PD-110 — USB CCID specifics the DeviceKit spec leaves open.", path: "tarwin/decisions/pd/pd-110-usb-ccid-specifics-the-devicekit-spec-leaves-open-ada495ab")
enum DecisionPD110UsbCcidSpecificsTheDevicekitSpecADA495AB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        USB CCID specifics the DeviceKit spec leaves open. One CCID command is on the bus at a time whichever slot it is for (readers declare bMaxCCIDBusySlots, commonly 1); slots take turns. Answers are matched by slot and sequence number; an answer to a command given up earlier is skipped and counted. A command unanswered for `responseMilliseconds` (re-armed by each time extension, at most `extensionLimit` of them) is given up with `transport`; `failureLimit` commands lost in a row fail the driver. A reader without an interrupt endpoint, or whose interrupt endpoint keeps failing, is asked GetSlotStatus every `pollMilliseconds`. A slot the reader reports as present and changed counts as a new card even when the reader only repeats itself, which costs the client a reset and never lets a swapped card pass for the old one.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2606, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
