import DocKit

/// DocKit conversion of `AR-043` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AR-043 — The rv64 TARWIN-K0002 stack-depth check is the hosted tool tarwin-stack-depth-rv64, run…", path: "tarwin/decisions/ar/ar-043-the-rv64-tarwin-k0002-stack-depth-check-is-d3ae2681")
enum DecisionAR043TheRv64TarwinK0002StackDepthD3AE2681 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The rv64 `TARWIN-K0002` stack-depth check is the hosted tool `tarwin-stack-depth-rv64`, run on the linked ELF image, with the same analysis, annotation file and refusals as the aarch64 tool (AA-041) against 80% of 24576 bytes by default. Functions are split at symbol boundaries; `$d`/`$x` mapping symbols and `STT_OBJECT` symbols delimit data in executable sections. Instructions are decoded at their own width (16-bit RVC or 32-bit). A frame is the deepest point `sp` reaches through `addi sp, sp, imm`, `c.addi sp` and `c.addi16sp`; any other instruction whose integer destination is `sp` (including `csrrw sp, …`) needs a `frame` annotation. `jal` and `jalr` that write `ra` or `t0` are calls, an `auipc` directly followed by `jalr` through its register is a direct transfer, `jalr`/`c.jr` through `ra` or `t0` without a link is a return, and bytes that are not a whole 16- or 32-bit instruction are refused. `Entry.S` ships its annotations in `stack-depth.annotations`; trap entry is charged 576 bytes, its 560-byte frame plus the worst 16-byte realignment below an interrupted `sp`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 fixes the rule and the 24 KiB stack but not how rv64 frames and edges are found. Sharing AA-041's method keeps one meaning of the check on every architecture. Clang emits no RISC-V mapping symbols with this toolchain, so the symbol type is the only statement of data in text; `ra` and `t0` are the two link registers of the psABI, so treating both as links cannot miss a call. Refusing undecodable bytes keeps data mistaken for code from being certified. Besides calls, a conditional branch or jump that leaves a function and falling off its end into the next symbol are edges, so a path through assembly labels is charged in full. A backward jump or branch to an earlier bare label joins the labels it spans into one function, unless a symbol typed as a function or the target of a direct call lies between (then it is a call cycle and needs `activations`). The annotation `foreign <symbol>` states that a symbol's bytes never run on a kernel stack; they are not decoded. A direct call to a label inside the calling function is not an activation of that function: it makes no call edge, and the function's frame must then be stated with `frame`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1730, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
