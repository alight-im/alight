import DocKit

/// DocKit conversion of `QE-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-022 — Soft-reboot validation is a separate end-to-end entry point, soft-reboot.sh, which runs…", path: "tarwin/decisions/qe/qe-022-soft-reboot-validation-is-a-separate-end-to-8010d1d6")
enum DecisionQE022SoftRebootValidationIsASeparate8010D1D6 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Soft-reboot validation is a separate end-to-end entry point, `soft-reboot.sh`, which runs `tarwin-update`'s QEMU probe composition for the selected ISAs on the harness's one-state tree snapshot. Its passing result is section 6.4 rule 3 evidence for the probe chain — boot-set verification, PCR 12 measurement, processor parking, trampoline entry and handoff validation — while its recorded boundary remains that no production kernel image links the probe and no real services or applications participate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6.4 rule 3 is orthogonal to the first boot's stage ladder, so placing it in `boundaries.tsv` would misstate a mechanism validation as progress toward `system-services`. Reusing the owner probe keeps the kernel-side verdict in the package that implements soft reboot; the end-to-end harness supplies the stable tree, toolchain admission and architecture selection rather than reimplementing the probe or claiming production-chain coverage it does not yet have.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2838, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
