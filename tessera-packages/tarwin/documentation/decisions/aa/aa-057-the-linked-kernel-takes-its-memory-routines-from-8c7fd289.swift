import DocKit

/// DocKit conversion of `AA-057` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-057 — The linked kernel takes its memory routines from the architecture package on every…", path: "tarwin/decisions/aa/aa-057-the-linked-kernel-takes-its-memory-routines-from-8c7fd289")
enum DecisionAA057TheLinkedKernelTakesItsMemory8C7FD289 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The linked kernel takes its memory routines from the architecture package on every architecture. `tessera/build/tarwin-kernel/build-kernel.sh` assembles `Sources/TarwinArch<Arch>Asm/Memory.S` (AR-045, AX-044, AR-047) beside `Entry.S`, checks that the object defines `memcpy`, `memmove`, `memset`, `memcmp` and `bcmp`, and links it; the composition's Swift definitions (`Sources/TarwinKernel/Memory.swift`) and the `-Xllvm -disable-loop-idiom-all` flag that kept the optimizer from turning them into calls to themselves are removed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.2: the kernel defines what the core library calls, and the architecture package is the one place assembly may appear. The Swift copies stood only by a compiler flag on one module, were byte loops and did not define `bcmp`, which the optimizer may emit for an equality compare. The assembly routines are leaves (section 8.3: nothing added to any stack path), are run by each package's `tests/MemoryRoutinesProbe`, and one definition per image is enforced by the link (a duplicate symbol fails it).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2382, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
