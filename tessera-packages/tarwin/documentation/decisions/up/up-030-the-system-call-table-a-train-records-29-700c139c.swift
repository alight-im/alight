import DocKit

/// DocKit conversion of `UP-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-030 — The system-call table a train records (§29.2) is the train's assignment of call numbers…", path: "tarwin/decisions/up/up-030-the-system-call-table-a-train-records-29-700c139c")
enum DecisionUP030TheSystemCallTableATrain700C139C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The system-call table a train records (§29.2) is the train's assignment of call numbers to calls, and its digest is SHA-256 over `"Tarwin system-call table v1" || NUL`, then for each call in ascending number order the number (`u64`), the length of its name (`u16`) and the name, then the number of calls (`u32`), all little-endian (`SystemCallTableHasher`). A kernel reports the digest as `runningSystemCallTable`, a generated source file: `tarwin-call-table-digest` reads the table `tarwin-syscall`'s `call-index` tool generates (`CallNumbers.swift`), refuses a declaration it cannot read, and writes the file; `--check` fails when the file no longer states that table, and the package's tests hold the two together.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §29.2 has every train record whether the table differs, and the path choice compares the record with what runs (UP-007), but nothing gave the table a value: the generated index holds names and numbers and no digest, and a kernel cannot enumerate names at run time without carrying them. Names are hashed with the numbers because the index is numbered in name order, so a renamed or exchanged call can leave the set of assigned numbers unchanged. The length prefix keeps two names from running together, and the count closes the table. A generated file rather than a build plugin because the kernel modules are also compiled freestanding from their source folders, outside SwiftPM.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2116, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
