import DocKit

/// DocKit conversion of `LD-126` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-126 — A process's entitlements enter the protected records through…", path: "tarwin/decisions/ld/ld-126-a-process-s-entitlements-enter-the-protected-records-eec47e01")
enum DecisionLD126AProcessSEntitlementsEnterTheEEC47E01 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A process's entitlements enter the protected records through `KernelProtectedData.recordProcess(owner:admission:jobCeiling:)` (`TarwinLoaderKernel`): it takes the loader's `LoaderExecutionAdmission`, installs the admitted mask within the job's ceiling as the process's entitlement record, and returns a `ProcessEntitlementRecord` whose `executableEntitlements` is read back from the stored record; that word is what process creation is given. A refused admission records nothing (`imageRefused`). `granted(_:to:)`, `narrow(_:jobCeiling:)` and `endProcess` act on that record; a record that does not read back is removed and the admission refused.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 7.2 step 1, 9.5 and 25.4 say entitlements come from the signed note and are held in protected data, and are silent on which call joins the loader's admission to the record. Reading the word back keeps the protected page the only source of what an executable is entitled to (tests `ProcessEntitlementTests`, with a benchmark at 20,000 live processes). No kernel process-creation path calls it yet.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2441, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
