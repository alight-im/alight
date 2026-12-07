import DocKit

/// DocKit conversion of `QE-011` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-011 — For tarboot's UEFI application, a stage word published by the kernel after the…", path: "tarwin/decisions/qe/qe-011-for-tarboot-s-uefi-application-a-stage-word-a156ab4f")
enum DecisionQE011ForTarbootSUefiApplicationAA156AB4F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        For tarboot's UEFI application, a stage word published by the kernel after the application's admission line and no refusal is credited as the steps between (slot selection to kernel entry) having been taken. The harness reads the stage once the boot processor is seen above the machine's memory, or late in the time the boot is allowed.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The application's console is firmware's and ends with boot services, so it cannot announce the installation as the raw payload does; only an entered kernel that admitted its handoff writes the word. Reading memory before the processor is in the kernel would scan the whole machine for nothing (QE-006).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2317, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
