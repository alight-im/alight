import DocKit

/// DocKit conversion of `IM-025` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IM-025 — The panic path is exercised by a build variant, not a runtime switch…", path: "tarwin/decisions/im/im-025-the-panic-path-is-exercised-by-a-build-4ac68009")
enum DecisionIM025ThePanicPathIsExercisedBy4AC68009 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The panic path is exercised by a build variant, not a runtime switch: `TARWIN_KERNEL_FAULT_PROBE=1` compiles the composition module alone with a conditional block that writes into the first thread's guard page after the bootstrap unless the panic-record region already holds a committed record, producing `tarwin-kernel-<arch>-probe.img`; `boot-check.sh <arch> <dir> - panic` passes when the boot after the reset publishes that record's cause. The released image contains no such code.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The fault, the exception entry, the capture, the record and the firmware reset have to be proven on the linked image, and a kernel that idles offers an observer no way to make it fault.
        """#)

        DocText("Rejected alternatives").docHeading(1).tocID("rejected-alternatives-1")

        DocMarkdown(#"""
        A boot option that provokes a fault (rejected: test behavior in the released kernel); injecting the fault through the emulator's debug interface (rejected: differs per emulator and architecture).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2268, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
