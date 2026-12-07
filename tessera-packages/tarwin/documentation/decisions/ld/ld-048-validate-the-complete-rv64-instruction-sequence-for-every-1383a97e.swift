import DocKit

/// DocKit conversion of `LD-048` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-048 — Validate the complete rv64 instruction sequence for every .tirtrap entry: for a code…", path: "tarwin/decisions/ld/ld-048-validate-the-complete-rv64-instruction-sequence-for-every-1383a97e")
enum DecisionLD048ValidateTheCompleteRv64InstructionSequence1383A97E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Validate the complete rv64 instruction sequence for every `.tirtrap` entry: for a code below 2048 the `ebreak` must be immediately preceded by `addi t0, zero, code`; otherwise it must be immediately preceded by the exact `%hi`/`%lo` `lui t0` and `addiw t0, t0` pair. The instructions must lie in the same file-backed executable segment as the listed `ebreak`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        TVISA §17.10 defines an rv64 trap with code `c` as the immediate-materialization sequence followed by `ebreak`, while the table entry names `c` and the `ebreak` offset. Checking only the final `ebreak` lets the table claim a code that the executed sequence does not carry; validating the sequence preserves the authoritative trap-code evidence.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1028, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
