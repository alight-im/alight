import DocKit

/// DocKit conversion of `LD-144` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-144 — Section 7.2 says \"the kernel caches verified, relocated-read-only-ready images per…", path: "tarwin/decisions/ld/ld-144-section-7-2-says-the-kernel-caches-verified-74046f86")
enum DecisionLD144Section72SaysTheKernel74046F86 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 7.2 says "the kernel caches verified, relocated-read-only-ready images per train" and section 25.3 rule 4 that revocation lists "are enforced at load", but not how a module name reaches a verified image, when an image verified once is verified again, or what a load meets while another load is verifying the same image. `ImageCatalog` (`tarwin-loader/Sources/TarwinLoader/ImageCatalog.swift`) is the table of the running train's frameworks by module name over caller-pinned records and a hash index, which the kernel serializes with its own lock. `open(module:)` answers `ready` (admitted, held), `judge` (this caller verifies the image outside the lock and reports with `settle`), `judging` (another load is verifying it: ask again), `refused` or `absent`. An image is judged by `nativeImageSharedAdmission` (`ExecutionAdmission.swift`), the section 7.2 step 1 and 2 checks that do not depend on the process; the one that does, the process's fixed `svec` scale (`TVISA-RT-0002`), is `nativeImageProcessScaleRefusal` on the shared answer (`ImageCatalogImage.admission`), and the two together give exactly what `nativeImageExecutionAdmission` gives. With an admission the judge stores what every process shares of the image (`ImageCatalogBuilt`: the executable segment with its page index and a framework's export index, built by `buildCatalogImage` in storage sized by `imageCatalogRequirement`, `ImageCatalogBuild.swift`); an image with no or several executable segments is not built. A refusal is stored as well, so an image that fails verification costs one verification, not one per launch that names it. What a judgement was made against (revocation list, trust store, developer mode, the day certificate validity is measured on) is one number, the catalog's epoch, which the kernel advances when any of them changes: an answer of an earlier epoch is judged again by the next load, which is offered the image's built state to keep; images already loaded are not disturbed, because the rule is enforced at load. A hold keeps an image and its built state until `close`; the last close of an image refused or removed meanwhile hands the built state back to be freed. `remove(name:)` frees the name at once, so a train's replacement can be installed while the old image still runs. `reclaim()` forgets the admitted image that has been unopened longest, for memory pressure. Every operation is independent of the number of frameworks installed or open (`ImageCatalogTests.testOpeningCostsTheSameAmongAMillionFrameworks`). Not done here: the kernel `ProcessImageProvider` that uses the catalog.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2681, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
