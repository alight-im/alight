import DocKit

/// DocKit conversion of `MM-081` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-081 — Zero-length Memory.read and Memory.write still require the appropriate handle right and…", path: "tarwin/decisions/mm/mm-081-zero-length-memory-read-and-memory-write-still-d207de32")
enum DecisionMM081ZeroLengthMemoryReadAndMemoryD207DE32 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Zero-length `Memory.read` and `Memory.write` still require the appropriate handle right and an offset no greater than the object size, but perform no user-memory access and accept any user address.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The calls accept byte-granular buffers without a minimum length; EX-009 makes empty user buffers access-free. Checking the handle and object extent preserves the calls' authority and range contract without inventing an address fault.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 801, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
