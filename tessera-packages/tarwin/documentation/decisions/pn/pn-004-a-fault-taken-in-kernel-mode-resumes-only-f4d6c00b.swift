import DocKit

/// DocKit conversion of `PN-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "PN-004 — A fault taken in kernel mode resumes only when the faulting program counter is a…", path: "tarwin/decisions/pn/pn-004-a-fault-taken-in-kernel-mode-resumes-only-f4d6c00b")
enum DecisionPN004AFaultTakenInKernelModeF4D6C00B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocText(#"""
        A fault taken in kernel mode resumes only when the faulting program counter is a registered copy-routine access in the image's fixup table; every other kernel fault panics.
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocText(#"""
        §18.3: "Kernel faults are either expected faults in copy routines or panics."
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2768, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row is the canonical source until the DocKit pipeline renders the converted tree end-to-end.
        """#)
    }
}
