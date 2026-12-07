import DocKit

/// DocKit conversion of `MM-074` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "MM-074 — Memory.read and Memory.write validate the complete object range and user-address…", path: "tarwin/decisions/mm/mm-074-memory-read-and-memory-write-validate-the-complete-d746426f")
enum DecisionMM074MemoryReadAndMemoryWriteValidateD746426F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `Memory.read` and `Memory.write` validate the complete object range and user-address arithmetic, then transfer in bounded chunks without a per-call byte limit. If a later user copy faults, the call returns InvalidArgument and earlier completed chunks remain transferred.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera §6.3 specifies byte-granular copies without a size cap or an atomicity guarantee. Bounded staging avoids untrusted-size kernel allocations; preflighting the object range prevents a known out-of-range request from partially modifying the object.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 794, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
