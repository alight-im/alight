import DocKit

/// DocKit conversion of `BO-079` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-079 — tarboot's rv64 images, the raw payload and the UEFI application, are built to run with…", path: "tarwin/decisions/bo/bo-079-tarboot-s-rv64-images-the-raw-payload-and-4aba3375")
enum DecisionBO079TarbootSRv64ImagesTheRaw4ABA3375 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarboot`'s rv64 images, the raw payload and the UEFI application, are built to run with landing pads enforced in supervisor mode: the Swift code is compiled with Zicfilp branch protection (a landing pad of label 0 at every function, indirect tail calls through `t2`) and without jump tables, the entry points and every assembly routine whose address is stored or passed begin with `lpad 0`, and the kernel is entered by a jump through `t1`, which is no link register, so the hart itself demands a landing pad of the kernel's first instruction. The build checks the result (`tarboot/soc/rv64/landing-pads.sh`): every code address the image stores, which is the addend of one of its relative relocations, has to hold a landing pad, or the build fails. `tarboot` itself keeps no shadow stack.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 5.1 requires Zicfilp and Zicfiss in supervisor mode, and BO-076 admits a hart on which a chain's machine-mode firmware already enforces them; `tarboot` runs in that same supervisor mode, so on such a machine its own first indirect call was a software-check exception in its trap vector, before admission could say anything. Where pads are not enforced `lpad` is a no-op (`auipc zero, 0`), so one image serves both kinds of chain. Label 0 is what the kernel's own build uses, and it matches any caller. Jump tables are indirect jumps to unpadded targets, so the compiler is told to branch instead, as the kernel build does. The kernel entry through a non-link register costs nothing and turns "the kernel begins with a landing pad" from a convention into something an enforcing hart checks at transfer. Shadow stacks need no change in code that neither pushes nor pops one: with Zicfiss on, code compiled without it runs unchanged, and the kernel sets up its own shadow stack on entry (section 6.7), so `tarboot` has no reason to carry the cost.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1766, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
