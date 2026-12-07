import DocKit

/// DocKit conversion of `EX-186` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-186 — Grant.request fails InvalidArgument in the kernel when the rights asked for do not…", path: "tarwin/decisions/ex/ex-186-grant-request-fails-invalidargument-in-the-kernel-when-12218ebd")
enum DecisionEX186GrantRequestFailsInvalidargumentInThe12218EBD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Grant.request` fails `InvalidArgument` in the kernel when the rights asked for do not include every right the caller's handle to the target carries.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera 14.3 lists exactly this error ("rights not a superset of current"), and the current rights are in the caller's handle table, which only the kernel reads.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 976, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
