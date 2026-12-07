import DocKit

/// DocKit conversion of `AA-041` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AA-041 — The aarch64 TARWIN-K0002 stack-depth check is the hosted tool…", path: "tarwin/decisions/aa/aa-041-the-aarch64-tarwin-k0002-stack-depth-check-is-ba26e154")
enum DecisionAA041TheAarch64TarwinK0002StackDepthBA26E154 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The aarch64 `TARWIN-K0002` stack-depth check is the hosted tool `tarwin-stack-depth-aarch64`, run on the linked ELF image. It splits executable sections into functions at symbol boundaries, takes each function's frame as the deepest point SP reaches below its entry value in a linear scan of its SP-writing instructions, takes call edges from `bl` and from `b` that leaves the function, and passes the graph to kcore's analysis (KC-018) against 80% of the stack size (32768 bytes by default). A tail call is charged on top of the caller's whole frame. The check refuses an image with a register-sized SP change, an indirect call or jump, a branch outside every function, or recursion, unless an annotation file states the frame, the complete callee set, that the jump is local, or the activation bound; an annotation naming an undefined symbol is refused. `Entry.S` ships its annotations in `stack-depth.annotations`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 8.3 requires the build to compute stack depth from the call graph but names no source for frames or edges. The linked image is the only artifact that includes assembly, inlining and outlining as they will run, and it needs no compiler support. Scanning linearly and charging tail calls in full can only overstate depth. Refusing what the image does not state keeps an unknown from being certified; requiring annotated symbols to exist keeps an exemption from outliving the function it described.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1508, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
