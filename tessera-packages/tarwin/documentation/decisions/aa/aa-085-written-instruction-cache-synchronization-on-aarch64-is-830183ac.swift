import DocKit

/// DocKit conversion of `AA-085` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-085 — Written-instruction cache synchronization on aarch64 is one architecture primitive over…", path: "tarwin/decisions/aa/aa-085-written-instruction-cache-synchronization-on-aarch64-is-830183ac")
enum DecisionAA085WrittenInstructionCacheSynchronizationOnAarch64830183AC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Written-instruction cache synchronization on aarch64 is one architecture primitive over an exact nonempty representable byte range. It reads `CTR_EL0` for the smaller of the instruction and data minimum cache-line strides, aligns the first address down to that stride, cleans every touched data line to the point of unification, invalidates every matching instruction line, completes each phase with inner-shareable barriers and returns after `ISB`. Cross-processor stop/restart discipline, mapping lifetime and permission remain composition obligations rather than hidden effects of the primitive.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §28.5 and OB-085 require instruction-cache synchronization after a debugger writes a break instruction or restores the replaced instruction, and loaders need the same operation between writing verified instructions and executing them. The architecture manuals leave line geometry implementation-defined, so a fixed 64-byte assumption would silently miss lines; deriving the stride from `CTR_EL0` is the architectural mechanism. Range validation is arithmetic only because the architecture cannot prove which translation a composition intends to synchronize. Tests: `InstructionCacheTests`; assembly link and ordering evidence in `check-entry-assembly.sh`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3067, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
