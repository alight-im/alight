import DocKit

/// DocKit conversion of `AX-044` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AX-044 — The memory routines that compiled Swift and the Embedded Swift core library call…", path: "tarwin/decisions/ax/ax-044-the-memory-routines-that-compiled-swift-and-the-aa82ee23")
enum DecisionAX044TheMemoryRoutinesThatCompiledSwiftAA82EE23 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The memory routines that compiled Swift and the Embedded Swift core library call (`memcpy`, `memmove`, `memset`, `memcmp`, `bcmp`) are assembly in `tarwin-arch-x64` (`Sources/TarwinArchX64Asm/Memory.S`, a file of its own so an image that already defines them can link `Entry.S` alone; empty on a hosted build). They are leaves that write only rax, rcx, rdx, rsi, rdi and r8 to r10, begin with `endbr64`, and `memcpy` is `memmove`. Forward copies and fills are `rep movsq`/`rep stosq` with a `rep movsb`/`rep stosb` tail; the descending copy an overlapping move needs is an explicit loop, so the direction flag is never set. Accesses are not aligned.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2 links nothing but the core library, so the kernel must define what that library calls, and for the reason given in the aarch64 decision AR-045 (a Swift loop is replaced by a call to the routine it implements) they are assembly, which only the architecture package may hold. The repeated string forms are the one encoding every x64 CPU executes with its fastest internal copy without the routine testing a CPUID bit before a per-CPU feature word exists. Setting DF for the backward copy would leave a window in which an NMI or machine check enters compiled code with DF set; an explicit loop removes the window instead of relying on every entry path to clear it. x64 never faults a supervisor access for alignment, so aligning would only add instructions. `tests/MemoryRoutinesProbe` runs them on QEMU from Embedded Swift and bounds their cost in executed instructions.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2159, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
