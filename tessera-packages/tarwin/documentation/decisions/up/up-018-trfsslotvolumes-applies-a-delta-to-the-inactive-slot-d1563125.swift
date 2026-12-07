import DocKit

/// DocKit conversion of `UP-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-018 — TrfsSlotVolumes applies a delta to the inactive slot's volume by the TRFS publication…", path: "tarwin/decisions/up/up-018-trfsslotvolumes-applies-a-delta-to-the-inactive-slot-d1563125")
enum DecisionUP018TrfsslotvolumesAppliesADeltaToTheD1563125 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TrfsSlotVolumes` applies a delta to the inactive slot's volume by the TRFS publication rule: sectors past the published tail are written, flushed, the head record is read back and hashed, and only then the other anchor is written with the next generation and flushed. It starts only when the volume's selected anchor names exactly the delta's base root and first unused sector, writes nothing below that sector, and afterwards re-selects the anchors and requires the target. A volume that already publishes the target (an installation interrupted between publishing and arming) is accepted without a write once a flush confirms it is durable. Anchor selection follows TRFS 1 "Mount and publication" and is tested for agreement with the TRFS package on damaged anchors.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS 1 leaves boot and update policy to its callers and its Swift API does not expose a volume's tail or accept foreign sectors. Publishing through the anchor last means a power cut at any point leaves the previous snapshot mountable and the retry overwrites only unpublished sectors, so the signed root stays reachable.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2104, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
