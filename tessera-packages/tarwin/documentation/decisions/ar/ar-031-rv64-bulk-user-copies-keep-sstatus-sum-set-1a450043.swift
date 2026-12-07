import DocKit

/// DocKit conversion of `AR-031` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-031 — rv64 bulk user copies keep sstatus.SUM set around the whole copy and mirror the aarch64…", path: "tarwin/decisions/ar/ar-031-rv64-bulk-user-copies-keep-sstatus-sum-set-1a450043")
enum DecisionAR031Rv64BulkUserCopiesKeepSstatus1A450043 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        rv64 bulk user copies keep sstatus.SUM set around the whole copy and mirror the aarch64 conservative shape: head bytes align both sides only when their low three address bits agree, qword chunks perform the aligned copy, tail bytes finish it, and otherwise every user access remains byte granular. Their recoverable boundary is four exact access labels per direction (head, chunk, tail and byte fallback) plus the two single-word primitives, published link-order as fourteen machine words. Input shape failure returns before setting SUM; a user-access fault resumes only at the matching fixup, which clears SUM and returns failure.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 requires user accesses bracketed by sstatus.SUM with exact fault recovery but does not choose the bulk-copy shape. RISC-V does not guarantee ordinary supervisor doubleword access to unaligned addresses: an implementation may trap or emulate it, breaking both performance and the exact fault boundary. Byte fallback for incompatible relative alignments is therefore the only portable correctness baseline, while same-alignment copies still use doubleword chunks.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1522, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
