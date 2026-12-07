import DocKit

/// DocKit conversion of `LT-018` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-018 — The §31 target probe (libtessera/Tests/TargetProbe) links its process image from…", path: "tarwin/decisions/lt/lt-018-the-31-target-probe-libtessera-tests-targetprobe-links-6862f574")
enum DecisionLT018The31TargetProbeLibtesseraTests6862F574 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The §31 target probe (`libtessera/Tests/TargetProbe`) links its process image from LibTessera's generated gate object alone inside the registered library range and reuses the machine bring-up of `tarwin-syscall/tests/UserTrapProbe` (boot code, page tables, trap entry, start-up stub) by path; the kernel half composes the handle, log, time and system-information providers behind the real trap decoders.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §34 asks for behaviour on all three instruction sets, and §10.1 makes the origin check part of that behaviour: with only the gate inside the range, a LibTessera call made from anywhere else in the image would end the process and fail the run. A second copy of the boot code would be a second thing to keep correct; the providers chosen are the ones that need no scheduler or address-space manager in the kernel half.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2190, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
