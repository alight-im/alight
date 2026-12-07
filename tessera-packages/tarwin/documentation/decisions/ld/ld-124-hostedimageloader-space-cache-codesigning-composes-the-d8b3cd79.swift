import DocKit

/// DocKit conversion of `LD-124` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-124 — HostedImageLoader(space:cache:codeSigning:) composes the hosted loader with the…", path: "tarwin/decisions/ld/ld-124-hostedimageloader-space-cache-codesigning-composes-the-d8b3cd79")
enum DecisionLD124HostedimageloaderSpaceCacheCodesigningComposesTheD8B3CD79 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `HostedImageLoader(space:cache:codeSigning:)` composes the hosted loader with the protected code-signing records. One image instance exists per (image identity, running train, records) in a `HostedImageCache` and is shared by the tasks that load the image; the running train is given by the kernel, not read from the image. Data segments are staged first, then the instance is named and marked executable, and every code page is paged in through `HostedProtectedData.pageIn` once, when the instance is made; the executable bytes mapped (and handed to trap rewriting) are only those prepared frames. A page that fails marks the instance invalid, unloads it and fails the load with `codeSignatureInvalid`, nothing mapped. An instance that is no longer executable is not shared again: the next load names a new one. A loader holds its instances until `close()` or deinitialization, and the last holder's release unloads the record; an unload refused because the caller executes for no CPU is retried at the cache's next operation. Page-in runs outside the cache lock; of two CPUs that page in the same image at once, one instance is kept and the other unloaded. The initializer without `codeSigning` loads without the records.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 7.2 fixes the load order and that verified images are cached per train and shared; section 25.3 rule 2 requires verification at every page-in but the hosted loader maps eagerly and keeps pages resident, so an instance's pages enter memory once. The spec is silent on who holds an instance on a hosted machine and on concurrent first loads. Holding the cache lock across verification would serialize first loads of unrelated images (benchmark `testLoadCostDoesNotGrowWithTheImagesOtherTasksHold`; tests `ProtectedLoadTests`). The hosted kernel is another package and still uses the older initializer, so the records are opt-in until it constructs them.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2438, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
