import DocKit

/// DocKit conversion of `AR-050` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-050 — tarwin-arch-rv64 is held to the section 8.1 kernel profile the same way: every function…", path: "tarwin/decisions/ar/ar-050-tarwin-arch-rv64-is-held-to-the-section-a80480db")
enum DecisionAR050TarwinArchRv64IsHeldToA80480DB {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-arch-rv64` is held to the section 8.1 kernel profile the same way: every function `@AnyContext`, assembly contexts on the `@_extern(c)` declarations, strict memory safety, `Rv64TrapFrame` and the private page-table root `@safe`. `tests/check-kernel-profile.sh` runs `tarwin-kernel-check` on the SIL for `riscv64-none-none-eabi` together with kcore's, then compiles both as kernel objects with `-Xcc -march=rv64imac_zicsr_zicfilp1p0 -Xcc -mabi=lp64 -Xcc -menable-experimental-extensions -Xcc -fcf-protection=branch -Xllvm -enable-machine-outliner=never` and fails if an instruction names a floating-point or vector register, if the object has unwind tables, or if an externally visible function does not begin with `lpad`. `rvRunGuest` checks the state block's word count before it reads the hstatus word. Open: the Zicfiss backward edge is not in Swift kernel objects. The Swift 6.4 compiler emits no `sspush`/`sspopchk` under `-fcf-protection=full` with `zicfiss` enabled, so until it does, or the kernel link step adds the `hw-shadow-stack` function attribute to the emitted IR, rv64 Swift code runs with return addresses protected only in the assembly paths.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Same reasons as AX-046. rv64 kernel code must not touch F, D or V state, which the trap frame saves only on entry from user mode, so kernel objects are built without those extensions and with the integer calling convention. Section 25.2 turns on Zicfilp landing-pad enforcement in S-mode, and Swift emits `lpad` only under `-fcf-protection=branch`. With the machine outliner on at `-Osize`, LLVM moves a whole small function including its `lpad` into an outlined body and leaves the entry as `auipc t2; jr t2`, which faults when reached by an indirect call; turning the outliner off is the only setting found that keeps the pad at the entry. `rvRunGuest` read `state[hstatus]` as an argument before `admits` compared the count, an out-of-bounds read on a short block. The kernel link scripts under `tessera/build` must pass the same options when they gain an rv64 payload.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2165, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
