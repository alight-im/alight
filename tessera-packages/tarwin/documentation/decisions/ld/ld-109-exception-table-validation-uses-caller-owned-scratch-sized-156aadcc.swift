import DocKit

/// DocKit conversion of `LD-109` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-109 — Exception-table validation uses caller-owned scratch sized exactly from the .eh_frame section extent.", path: "tarwin/decisions/ld/ld-109-exception-table-validation-uses-caller-owned-scratch-sized-156aadcc")
enum DecisionLD109ExceptionTableValidationUsesCallerOwned156AADCC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Exception-table validation uses caller-owned scratch sized exactly from the `.eh_frame` section extent. The scratch holds a sorted u64 FDE-start index growing forward and sorted 20-byte CIE encoding records growing backward, bounded together by the section's minimum eight-byte record size; negative LSDA action references are validated by a constant-memory second scan after the filter table position is known. Installation pipelines receive a separate exception scratch buffer and prove it disjoint from immutable image input, staged memory, binding scratch, rollback and protection-output storage before staging.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.2 item 4 makes trap/unwind registration part of kernel loading, while §8.2 forbids implicit allocation. Validating arbitrary CIE back-references and binary-search-table targets requires cross-record indexing; growable arrays, sets and dictionaries are not kernel storage. Because records are already encountered in ascending file order, compact sorted indexes make lookups logarithmic and preserve linear overall validation without inventing a format limit. Opposite growth uses only the storage the encountered record mix needs while retaining one predeclared upper bound. Separate scratch is required even though it is transient: reuse of binding or rollback memory would let validation writes violate failure atomicity or corrupt protection state.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1461, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
