import DocKit

/// DocKit conversion of `LT-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-022 — memoryReserve takes its alignment as a required argument: a nonzero power of two, which…", path: "tarwin/decisions/lt/lt-022-memoryreserve-takes-its-alignment-as-a-required-argument-9ee8ca78")
enum DecisionLT022MemoryreserveTakesItsAlignmentAsA9EE8CA78 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `memoryReserve` takes its alignment as a required argument: a nonzero power of two, which the kernel further holds to whole pages. LibTessera refuses zero itself and `threadSpawn` passes the runtime's page size. The address hint of `memoryReserve` and `memoryMap` is passed to the kernel unchanged, zero included; LibTessera never chooses an address.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        LibTessera.md section 6.3 gives `Memory.reserve(length, alignment, hint)` no value meaning "any alignment", and the kernel's handler refuses zero as an invalid argument, so a default of zero was a call that could only fail. The page size is known only from `System.info` (section 6.1), so LibTessera cannot substitute it. Placement belongs to the kernel (section 13.9 randomizes stacks and heap regions); a library that picked a floor when the caller gave none would fix the addresses the kernel is required to randomize.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2194, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
