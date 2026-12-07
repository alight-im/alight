import DocKit

/// DocKit conversion of `E2E-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "E2E-001 — The section 6 end-to-end validator treats the boot boundary boots, tarboot's handoff…", path: "tarwin/decisions/e2e/e2e-001-the-section-6-end-to-end-validator-treats-b38a860c")
enum DecisionE2E001TheSection6EndToEndB38A860C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The section 6 end-to-end validator treats the boot boundary boots, tarboot's handoff scenarios, the slot scenarios and the soft-reboot probe as one matrix run over one snapshot of the tree. Matrix entries whose chain exists but cannot yet be built are explicit `implementation-boundary` rows rather than skipped validations: x64 UEFI handoff and slot scenarios stop at the boot-path test kernel's missing x64 entry, and rv64 UEFI handoff and slot scenarios stop at the aarch64-only platform stand-in. The validator does not substitute a harness kernel or firmware admission shim of its own.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 6 requires end-to-end evidence on every architecture but does not define how partial implementations are represented. Recording the exact missing link in the validation matrix keeps incomplete coverage visible and regression-checkable without letting the harness become a second implementation of tarboot or its test kernel; owner suites remain the only source of pass/fail evidence for chains they can build.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2862, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
