import DocKit

/// DocKit conversion of `AX-028` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-028 — x64 bulk user copies keep AC set around the whole copy and use ordinary qword MOV…", path: "tarwin/decisions/ax/ax-028-x64-bulk-user-copies-keep-ac-set-around-49fe1e5f")
enum DecisionAX028X64BulkUserCopiesKeepAc49FE1E5F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        x64 bulk user copies keep AC set around the whole copy and use ordinary qword MOV chunks after aligning the user side, without requiring the kernel side to share that alignment. Their recoverable fault boundary is therefore three exact access labels per direction (head byte, qword chunk and tail byte) plus the two single-word primitives, published link-order as twelve machine words. Input shape failure returns before STAC; a user-access fault resumes only at the matching fixup, which clears AC and returns failure, while a kernel-side fault is never an expected copy fault.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 10.3 requires all user memory access to use copy routines bracketed by STAC/CLAC with exact fault recovery but does not choose the bulk-copy shape. Unlike aarch64 and rv64, x64 ordinary supervisor MOV is architecturally valid unaligned, so forcing byte copies whenever relative alignments differ would multiply common IPC cost without buying correctness. Separating the user-access instruction from the kernel-side instruction preserves the essential invariant that only a user access can redirect to a fixup.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1521, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
