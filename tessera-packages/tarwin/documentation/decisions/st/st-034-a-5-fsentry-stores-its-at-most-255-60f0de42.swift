import DocKit

/// DocKit conversion of `ST-034` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "ST-034 — A.5 FsEntry stores its at-most-255-byte name in fixed inline storage and encodes or…", path: "tarwin/decisions/st/st-034-a-5-fsentry-stores-its-at-most-255-60f0de42")
enum DecisionST034A5FsentryStoresItsAt60F0DE42 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A.5 `FsEntry` stores its at-most-255-byte name in fixed inline storage and encodes or decodes through caller-supplied byte buffers. Array-valued initializers and serializers remain only in non-Embedded hosted builds as compatibility conveniences for user-space servers and tests; kernel code borrows the exact live bytes or writes into ring share memory without allocating. The wire shape, including the empty root-attribute name, is unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Appendix A.5 fixes metadata exchange but not the kernel representation of a variable-length entry. Swift arrays allocate and therefore cannot be the kernel wire type under §8.2. Inline storage keeps the format's hard 255-byte bound exact, while hosted-only wrappers preserve the user-space server API without making allocation part of the kernel fast path or wire contract.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1392, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
