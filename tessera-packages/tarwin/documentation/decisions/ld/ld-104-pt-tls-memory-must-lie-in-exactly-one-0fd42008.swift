import DocKit

/// DocKit conversion of `LD-104` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-104 — PT_TLS memory must lie in exactly one PT_LOAD at the same image displacement.", path: "tarwin/decisions/ld/ld-104-pt-tls-memory-must-lie-in-exactly-one-0fd42008")
enum DecisionLD104PtTlsMemoryMustLieIn0FD42008 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        PT_TLS memory must lie in exactly one PT_LOAD at the same image displacement. When `p_filesz` is nonzero, that file-backed prefix must also lie in the load segment's file bytes at the identical displacement; when `p_filesz` is zero the file offset has no bytes to authenticate or copy, so only the in-memory containment and alignment rules apply.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §7.1 adopts ELF64 PT_TLS but does not spell out the ELF containment invariant or the meaning of a zero-length file prefix. Requiring exact displacement prevents the loader from copying unauthenticated or unrelated file bytes as a thread template, while exempting the zero-length case avoids inventing authentication coverage for bytes that do not exist.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1456, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
