import DocKit

/// DocKit conversion of `QE-014` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-014 — On x64 run.sh boots the staged kernel and its probe variants through KVM on the host…", path: "tarwin/decisions/qe/qe-014-on-x64-run-sh-boots-the-staged-kernel-a8f9df4b")
enum DecisionQE014OnX64RunShBootsTheA8F9DF4B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On x64 `run.sh` boots the staged kernel and its probe variants through KVM on the host processor when the machine is itself x64, offers KVM and `BOOT_X64_CPU` is unset; the variable remains the operator's override.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        QEMU's emulated x64 processors lack the speculation controls section 5.1 mandates, so a boot under them stops at the kernel's processor admission even when the kernel is correct. KVM is the machine's own x64 processor under QEMU, the closest emulation of the hardware the section requires; making it the harness default keeps the x64 boundary about the implementation rather than about a processor QEMU invented.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2320, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
