import DocKit

/// DocKit conversion of `OB-125` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-125 — The remote stub answers qXfer:memory-map:read with a canonical XML document derived…", path: "tarwin/decisions/ob/ob-125-the-remote-stub-answers-qxfer-memory-map-read-3e0618ee")
enum DecisionOB125TheRemoteStubAnswersQxferMemory3E0618EE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The remote stub answers `qXfer:memory-map:read` with a canonical XML document derived from typed composition region facts, never from XML a composition encoded itself. A region list is evidence only when every index names a positive-length region whose end does not wrap and which neither overlaps nor precedes the region before it; anything else is no memory map: the capability is absent from `qSupported` and reads receive the protocol's unsupported empty reply. The document is fixed-form — no interior whitespace, one `memory` element per region in ascending order with lowercase minimal hexadecimal `0x` start and length, the type attribute the protocol's `ram`, `rom` or `flash` — regenerated deterministically into fixed scratch before the frame starts for every chunk, with the same `m`/`l` chunking, escaping and empty-final-chunk rules as the target description. Only an empty annex is the read. The serial, network-endpoint and network-device composition boundaries pass the region count and accessor through unchanged.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 28.5 requires the GDB remote protocol but does not enumerate its memory-region evidence. Before this decision a debugger had no way to know which addresses exist or what backs them: over the polled serial line every probe of a hole costs a full round trip at line rate, and nothing stopped the debugger planting a software break instruction in memory the machine cannot patch, which the protocol's memory types exist to prevent. Deriving the document from typed regions keeps the wire encoding in one place instead of letting every composition encode XML its own way, and validating the list before advertising keeps partial or contradictory maps from silently misattributing the memory a boot-failure diagnosis reads.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 115, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
