import DocKit

/// DocKit conversion of `ST-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-022 — TRFS record validation rejects any record that uses a file-system object whose…", path: "tarwin/decisions/st/st-022-trfs-record-validation-rejects-any-record-that-uses-27cec30f")
enum DecisionST022TrfsRecordValidationRejectsAnyRecord27CEC30F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        TRFS record validation rejects any record that uses a file-system object whose allocation index is not already in the immutable past. Directory-entry parents, data mappings and truncate barriers must name objects before the record sector; a nonempty directory target must likewise be created before the name. An inode may be at its own object index only because that is its creation record, while every later inode update is strictly after it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TRFS defines object IDs as the allocation index of the creation inode, but the v1 validation rules did not say how much of that lineage is checked while demand-verifying one chain. These inequalities are implementable without scanning history or weakening lazy validation: they reject records whose object could not yet exist while still permitting update records that correctly reuse the original object ID. They do not prove exact creation lineage, which demand verification cannot know without walking older records; they enforce only the necessary temporal ordering implied by the format.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1380, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
