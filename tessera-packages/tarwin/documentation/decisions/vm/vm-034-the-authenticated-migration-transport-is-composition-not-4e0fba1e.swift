import DocKit

/// DocKit conversion of `VM-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-034 — The authenticated migration transport is composition, not another wire position: memory…", path: "tarwin/decisions/vm/vm-034-the-authenticated-migration-transport-is-composition-not-4e0fba1e")
enum DecisionVM034TheAuthenticatedMigrationTransportIsComposition4E0FBA1E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The authenticated migration transport is composition, not another wire position: memory full-image, dirty-memory and stopped-state emitters seal each canonical revision-1 frame in exactly one self-delimiting TVMA envelope before handing it to the byte-stream callback. Envelope acceptance authenticates and canonically validates the complete inner frame before invoking the memory or state receiver, returns the consumed byte count for concatenated streams, and treats a receiver's false answer as fail-closed pre-effect rejection while leaving that receiver's next sequence as the sole retransmission position. No additional length prefix, acknowledgment number or retry cursor exists in this composition.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 24.4 requires live migration but does not specify how the canonical frame wires, TVMA authentication and receiver sequence positions compose. Duplicating length or retry state could disagree with the authenticated header or receiver and create ambiguous retransmission after a lost frame. The envelope already carries a bounded inner-frame length, and the receivers already define exact positions and definite pre-application backpressure; the narrow transport boundary therefore validates then delegates. Distinguishing protocol rejection from backpressure at this layer would require exposing receiver internals without changing the required safe outcome—no effect, no sequence advance and retransmission only from the acknowledged position.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1899, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
