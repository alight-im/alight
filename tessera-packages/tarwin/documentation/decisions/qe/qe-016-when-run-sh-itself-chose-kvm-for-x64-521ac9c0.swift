import DocKit

/// DocKit conversion of `QE-016` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "QE-016 — When run.sh itself chose KVM for x64 (QE-014), tarboot's x64 UEFI chains run on the…", path: "tarwin/decisions/qe/qe-016-when-run-sh-itself-chose-kvm-for-x64-521ac9c0")
enum DecisionQE016WhenRunShItselfChoseKvm521AC9C0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        When `run.sh` itself chose KVM for x64 (QE-014), tarboot's x64 UEFI chains run on the same host processor: tarboot's runner receives `GUEST_CPU=host` and the harness's QEMU wrapper adds `-accel kvm`. An operator-set `BOOT_X64_CPU`, `GUEST_CPU` or `TARWIN_E2E_ACCEL` remains an override.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The direct kernel entries and the boots of the same kernel through tarboot were measuring two different processors: the first the host's, the second a QEMU CPU model that section 5.1 always refuses. Using one default keeps the chain boundary about the implementation; because tarboot's runner owns the rest of the machine command line, the wrapper is the one place the accelerator can be added without redefining that runner.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2321, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
