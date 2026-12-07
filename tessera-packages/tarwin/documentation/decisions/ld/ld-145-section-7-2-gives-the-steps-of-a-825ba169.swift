import DocKit

/// DocKit conversion of `LD-145` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-145 — Section 7.2 gives the steps of a load and section 13.9 the image window an image is…", path: "tarwin/decisions/ld/ld-145-section-7-2-gives-the-steps-of-a-825ba169")
enum DecisionLD145Section72GivesTheSteps825BA169 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 7.2 gives the steps of a load and section 13.9 the image window an image is placed in at random, but not which part of the kernel finds a module's image, where the memory a load needs comes from, or what a load does while another verifies the same image or when memory runs out halfway. `CatalogImageProvider` (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/CatalogImageProvider.swift`) is the `ProcessImageProvider` of a kernel: one per process, over the train's `ImageCatalog`, the image cache and the process's address space. What only the composed kernel has reaches it through `ImageLoadKernel`: the catalog's lock, pinned zeroed memory, CSPRNG words (section 25.5), the judgement of an image against the kernel's trust state (`nativeImageSharedAdmission`), the image cache's `acquire` and `release`, the machine that reads an image's storage, and the architecture's binder with its scratch size. `find(module:)` opens the framework in the catalog; told to judge, it judges and builds the image's shared state (`buildCatalogImage`) with the lock released, so no load of another image waits behind a signature check, and reports with `settle`; told another load is judging, it calls `awaitJudgement` and asks again. When memory for the shared state is short the judgement is given up with the new `ImageCatalog.abandon`, which records nothing against the image, so a shortage is never remembered as a refusal and the next load judges. A framework the judgement refuses is reported by the new `ProcessImageFound.refused` with nothing pinned, and `ProcessImageSet` refuses the load with that reason. The process's own check, its fixed `svec` scale, is made on the shared answer. What one process needs of one image (import addresses, page plans, staging, binder scratch) is a single block whose address is the resources' token; the shared state is a single block whose address is the catalog's token; `giveBack` closes the catalog hold and frees the block, and frees shared state the catalog hands back as discarded. The process's executable is not installed under a module name: the kernel judges it with `nativeImageExecutionAdmission` and `pinExecutable` builds its state for that one open. `place` sizes and aligns the reservation with the new `imageReservationRequirement` (`ImagePlacement.swift`), draws a base with `ImagePlacementSpace` over the process's own image reservations, kept sorted in caller storage, and reserves it in the address space; a draw the address space refuses (something else of the process lies there) is drawn again, up to 64 times. A load therefore costs the same however many frameworks are installed or loaded by other processes (`CatalogImageProviderBenchmarks`); a placement reads the process's own reservations, which its image capacity bounds. `reclaimIdleImage` frees the longest-unused image's shared state under memory pressure. Not done here: no kernel image conforms to `ImageLoadKernel` yet, and the generic provider is compiled by the loader-memory embedded check but not specialized there.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2682, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
