import DocKit

/// DocKit conversion of `IM-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-036 — The kernel link places tarwin_stack_check_failed and the function it calls directly…", path: "tarwin/decisions/im/im-036-the-kernel-link-places-tarwin-stack-check-failed-32a950d9")
enum DecisionIM036TheKernelLinkPlacesTarwinStack32A950D9 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The kernel link places `tarwin_stack_check_failed` and the function it calls directly after the entry assembly, ahead of every compiled function, and rv64 modules are compiled with `-riscv-min-jump-table-entries` at its maximum.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §8.3 requires the stack-depth check to prove a bound for every kernel entry. The check reads a function whose last instruction is its call of `__stack_chk_fail` as continuing into the function placed next; when that neighbour was the stack-guard entry, each such function of the panic path closed a cycle through the panic and no bound existed. Placing the entry where no compiled function precedes it removes the false edge without an annotation. On rv64 a function optimized for size ignores `-max-jump-table-size=0`, and a jump table is an indirect jump the check cannot follow and a branch without a landing pad (§13.14); the RISC-V option suppresses the tables for every function.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2279, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
