import DocKit

/// DocKit conversion of `PN-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PN-004 — A fault taken in kernel mode resumes only when the faulting program counter is a…", path: "tarwin/decisions/pn/pn-004-a-fault-taken-in-kernel-mode-resumes-only-f4d6c00b")
enum DecisionPN004AFaultTakenInKernelModeF4D6C00B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A fault taken in kernel mode resumes only when the faulting program counter is a registered copy-routine access in the image's fixup table; every other kernel fault panics.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §18.3: "Kernel faults are either expected faults in copy routines or panics."
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2768, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
