import DocKit

/// DocKit conversion of `AR-060` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-060 — tarwin-stack-depth-rv64 proves the compiler's jump tables from the image, as the…", path: "tarwin/decisions/ar/ar-060-tarwin-stack-depth-rv64-proves-the-compiler-s-7bdac46c")
enum DecisionAR060TarwinStackDepthRv64ProvesThe7BDAC46C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-stack-depth-rv64` proves the compiler's jump tables from the image, as the aarch64 tool does (AA-051), so `switch` dispatch needs no annotation. `JumpTable.swift` accepts an indirect jump only when it finds, directly above it: a constant bound (`li`, or `lui` and `addi`) and an unsigned guard on it (`bltu bound, index` admits bound + 1 entries, `bgeu index, bound` admits bound); then, with no other branch, jump or undecoded instruction and no write to sp, the index shifted by the entry's size, added to an `auipc`/`addi` table address, loaded, and added to a `pc`-relative base. Every admitted entry is read from a section that is loaded and not writable, and each must lead to the start of an instruction of the same function. No branch or call of the image, and no entry of any proven table, may land between the bound and the jump. A proven jump is reported as `.localJump` and adds no edge; anything else stays an indirect jump the check refuses. A function may be named by any symbol at its address (a function-typed symbol names it, the others are aliases annotations may use), and an `activations` line is passed to kcore as a stated limit (KC-026), so it bounds a function in a call cycle only together with limits for the cycle's other functions.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 fails the build on a path that cannot be bounded; a table jump the tool could not read made every linked rv64 kernel unbounded, and a `jumps` annotation per compiled `switch` would be an unchecked claim that breaks with every compiler change. The shape is what LLVM emits for position-independent rv64 code with Zicfilp (the jump goes through t2, the software-guarded register); it was checked on compiled C and on the linked kernel, whose tables interleave unrelated constant loads. A signed guard, a table in writable memory, a guard admitting more entries than lead into the function and a branch into the guarded run are each refused by `tests/check-stack-depth.sh` on `StackDepthFixture/JumpTable.S`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2519, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
