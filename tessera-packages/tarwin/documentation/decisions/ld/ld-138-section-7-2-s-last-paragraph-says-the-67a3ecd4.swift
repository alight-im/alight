import DocKit

/// DocKit conversion of `LD-138` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-138 — Section 7.2's last paragraph says the kernel caches verified images per train and maps…", path: "tarwin/decisions/ld/ld-138-section-7-2-s-last-paragraph-says-the-67a3ecd4")
enum DecisionLD138Section72SLastParagraph67A3ECD4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 7.2's last paragraph says the kernel caches verified images per train and maps the same pages into every process that loads them, but not what finds an image's shared state for a load, how long a cached image stays, or how a load's bookkeeping is kept apart from another's. `TarwinLoaderMemory` (`ImageInstanceCache.swift`) fixes it. `ImageInstanceCache` holds, over storage the kernel pins, one instance (`ImageCodeState`, `ImageDataState`, `ImageInstanceRecord`) per pair of running train and build identifier, indexed by `ImageSharingCache`, and one table of attachments for all of them. A load is `acquire` (the instance is found or made, and one attachment is reserved for the load), then `loadProcess`, `loadBoundProcess` or `launchExecutable` with the hold's storage and train word, then `release` once the load was refused or the process unloaded. The cache's exclusion covers `acquire` and `release` only; the load itself runs under the instance's exclusion (LD-136), and takes the attachment the cache reserved instead of popping a free list, so loads of different instances never touch shared list state. Each hold carries a serial, kept in its attachment through attach and detach; `release` refuses a hold whose serial or instance does not match, so a hold is given back once and a hold of an evicted instance is refused. The last hold's release requires the instance to be unloaded (no process attached, no code object, no template, no code-signing reference) and removes it from the cache; an image is cached for as long as a load holds it and not after. The train word in the code-signing record is `year << 16 | month << 8 | week` of the running train.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        An instance is destroyed by its last unload already (LD-136), so an entry kept after it would name storage with nothing verified in it; evicting with the last hold keeps one lifetime. Reserving the attachment under the cache's lock makes a load unable to fail for want of one after the instance was found, and keeps the per-load cost independent of the instances cached (benchmark `ImageInstanceCacheBenchmarks`).
        """#)

        DocText("Specification references").docHeading(1).tocID("specification-references")

        DocMarkdown(#"""
        Section 7.2 names the cache and its key (train) but no operation, lifetime or capacity behaviour.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2634, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has more populated cells than the headed Decision and Reason columns; additional cells are preserved under descriptive headings rather than being compressed away.
        """#)
    }
}
