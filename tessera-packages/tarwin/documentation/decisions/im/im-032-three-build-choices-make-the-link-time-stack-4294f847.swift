import DocKit

/// DocKit conversion of `IM-032` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-032 — Three build choices make the link-time stack-depth check (§8.3) decidable on the…", path: "tarwin/decisions/im/im-032-three-build-choices-make-the-link-time-stack-4294f847")
enum DecisionIM032ThreeBuildChoicesMakeTheLink4294F847 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Three build choices make the link-time stack-depth check (§8.3) decidable on the composed image. `__stack_chk_fail` enters the stack-check panic through an indirect jump after loading the boot thread stack's top, on all three architectures. The rv64 kernel is compiled without jump tables, as the x64 one already is. On x64 and rv64 a call that does not return is followed by a trap instruction.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The architecture packages' checks treat an annotated indirect jump with a zero frame as the root of a new stack, which is what a failed guard's panic is; a direct jump charged the panic path to every function with a protector and closed a cycle through the panic sequence. A jump table is an indirect jump whose targets the check cannot see. A function that ends in a call is read as running on into the function placed after it; a trap there states that it does not, and stops a processor that returned from such a call.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        Per-function `jumps` annotations for each table (rejected: the symbol names of specializations change with every compiler or source change); ordering sections so that nothing reachable from the panic sequence follows such a call (rejected: holds only for one layout).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2275, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
