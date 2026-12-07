import DocKit

/// DocKit conversion of `IM-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-016 — Every kernel module is compiled with the architecture's forward-edge landing pads: x64…", path: "tarwin/decisions/im/im-016-every-kernel-module-is-compiled-with-the-architecture-a2205ac7")
enum DecisionIM016EveryKernelModuleIsCompiledWithA2205AC7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Every kernel module is compiled with the architecture's forward-edge landing pads: x64 `-fcf-protection=branch` with switch jump tables disabled (the entry enables IBT without NOTRACK, and a jump-table dispatch is a NOTRACK jump; the build refuses an image containing one), aarch64 `-mbranch-protection=bti` with every executable kernel leaf a guarded page (GP), rv64 `-fcf-protection=branch` for Zicfilp with the handoff enabling supervisor landing pads (menvcfg.LPE; QEMU's M-mode staging prologue sets it). `tarwin-image-link --landing-pads required` refuses an image in which a relocated pointer into the code does not name a landing pad (`endbr64`; `bti c`/`j`/`jc`, `paciasp`, `pacibsp`; `lpad` of any label), excepting only the offsets listed by `--not-branched`: the vector table or trap entry, which the processor enters by exception, and the code boundary symbol.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §13.14 requires kernel code mapped read-execute with BTI or IBT landing pads but leaves how the composition obtains them open. Proving the pads at link time turns a missing pad from a control-protection fault on the first hardware that enforces it into a build failure; address-taken code is exactly the set of relocated code pointers in a position-independent image.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2259, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
