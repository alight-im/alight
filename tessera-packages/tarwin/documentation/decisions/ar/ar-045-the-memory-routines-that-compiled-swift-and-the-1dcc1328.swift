import DocKit

/// DocKit conversion of `AR-045` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-045 — The memory routines that compiled Swift and the Embedded Swift core library call…", path: "tarwin/decisions/ar/ar-045-the-memory-routines-that-compiled-swift-and-the-1dcc1328")
enum DecisionAR045TheMemoryRoutinesThatCompiledSwift1DCC1328 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory routines that compiled Swift and the Embedded Swift core library call (`memcpy`, `memmove`, `memset`, `memcmp`, `bcmp`) are assembly in `tarwin-arch-aarch64` (`Sources/TarwinArchAarch64Asm/Memory.S`, a file of its own so an image that already defines them can link `Entry.S` alone; empty on a hosted build). They are leaves using only x0 to x7, make every access wider than a byte at an aligned address, and `memcpy` is `memmove`. Source and destination that cannot both be aligned are copied byte by byte.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 links nothing but the core library, so the kernel must define what that library calls. Written in Swift, a fill or copy loop is recognised by the compiler and replaced with a call to the routine it is the body of (observed: `memset` calling `memset`), and Swift has no way to forbid that per function; assembly is the one form that cannot recurse, and the architecture package is the only place assembly may appear. Aligned accesses only because the boot path runs with the MMU off, where aarch64 treats memory as device memory and an unaligned access faults. An overlapping `memcpy` is undefined in C; making it a `memmove` costs two instructions and removes the undefined case (safest first).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1732, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The identifier AR-045 appears 2 times in the markdown ledger; this is occurrence 1 in source order, preserved as a distinct row.
        """#)
    }
}
