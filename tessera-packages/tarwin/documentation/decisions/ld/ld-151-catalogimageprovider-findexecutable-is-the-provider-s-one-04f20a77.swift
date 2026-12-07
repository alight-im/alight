import DocKit

/// DocKit conversion of `LD-151` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-151 — CatalogImageProvider.findExecutable is the provider's one executable-opening operation.", path: "tarwin/decisions/ld/ld-151-catalogimageprovider-findexecutable-is-the-provider-s-one-04f20a77")
enum DecisionLD151CatalogimageproviderFindexecutableIsTheProviderS04F20A77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `CatalogImageProvider.findExecutable` is the provider's one executable-opening operation. Process creation supplies the executable's file; the provider asks `ImageLoadKernel.judgeExecutable` for the executable judgement of section 7.2 steps 1 and 2, including the process's fixed `svec` scale, before it pins anything. An admitted image's page index is built for that open alone because an executable has no catalog entry or export index; the result type has no impossible `missing` case, a refusal pins nothing and is not remembered against the file, a judgement without memory is `exhausted`, and the executable-only pinning helper is private so callers cannot separate pinning from judgement.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.2 makes executable admission process-specific (`TVISA-RT-0002`) where framework admission can be shared per train, and section 25.3 makes the trust decision inseparable from loading. Keeping the executable outside `ImageCatalog` preserves the catalog's module-name invariant; keeping judgement inside the provider operation prevents a process-creation integration from pinning unjudged bytes or losing the entitlements word it must hand process creation. Tests `CatalogImageProviderTests.testARefusedExecutablePinsNothingAndCanBeRetried`, `testExecutableJudgementIsAskedWithTheProcessVScale` and the executable-admission memory case in `testAJudgementWithoutMemoryRecordsNothingAgainstTheImage`; benchmark `CatalogImageProviderBenchmarks.testFindingAnExecutableCostsTheSameAmongManyInstalledFrameworks`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2752, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
