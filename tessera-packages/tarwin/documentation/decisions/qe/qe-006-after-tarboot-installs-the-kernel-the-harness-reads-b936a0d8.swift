import DocKit

/// DocKit conversion of `QE-006` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-006 — After tarboot installs the kernel the harness reads the stage word the kernel publishes…", path: "tarwin/decisions/qe/qe-006-after-tarboot-installs-the-kernel-the-harness-reads-b936a0d8")
enum DecisionQE006AfterTarbootInstallsTheKernelTheB936A0D8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        After tarboot installs the kernel the harness reads the stage word the kernel publishes in its boot record out of the running machine through QEMU's monitor: the pages around the boot processor's translated program counter first, all of memory only if no word is there, one read per page. A span holding more than one stage word yields no stage. A tarboot image that prints nothing and whose boot processor executes outside memory is recorded as started and trapped before it bound a console.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The composed kernel has no console and tarboot tells nobody where it placed the image (section 7.6). The record page lies inside the image the processor is executing, so the read does not grow with the machine's memory in the usual case.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2312, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
