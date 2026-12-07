import DocKit

/// DocKit conversion of `AR-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-047 — The memory routines that compiled Swift and the Embedded Swift core library call…", path: "tarwin/decisions/ar/ar-047-the-memory-routines-that-compiled-swift-and-the-0010c50c")
enum DecisionAR047TheMemoryRoutinesThatCompiledSwift0010C50C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory routines that compiled Swift and the Embedded Swift core library call (`memcpy`, `memmove`, `memset`, `memcmp`, `bcmp`) are assembly in `tarwin-arch-rv64` (`Sources/TarwinArchRv64Asm/Memory.S`, a file of its own so an image that already defines them can link `Entry.S` alone; empty on a hosted build). They are leaves that write only a0 to a2 and t0 to t6, begin with a landing pad, use base integer instructions only (no compressed, bit-manipulation or vector encodings), make every access wider than a byte at an aligned address, and `memcpy` is `memmove`. Source and destination that cannot both be aligned are copied byte by byte; two unequal words in a comparison are compared again byte by byte rather than byte-reversed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 links nothing but the core library, so the kernel must define what that library calls; assembly for the reason given in the aarch64 decision AR-045. The privileged architecture lets an implementation trap a misaligned access, and firmware emulation of it is slow and unavailable before the kernel owns its trap vector, so aligned accesses are the only form safe on the boot path. Base instructions only because the routines run before the hart's extension state (vector, floating point) is enabled and must not depend on what a later feature admission decides; `rev8` would save at most eight byte steps once per unequal comparison. The alignment rule is checked statically (QEMU does not trap misaligned accesses, so execution cannot prove it): every doubleword access has a multiple-of-eight displacement from a cursor the code aligned, and no halfword or word access exists. `tests/MemoryRoutinesProbe` runs them on QEMU from Embedded Swift with floating point off and bounds their cost in retired instructions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2161, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
