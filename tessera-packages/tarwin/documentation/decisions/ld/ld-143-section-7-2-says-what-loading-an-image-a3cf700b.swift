import DocKit

/// DocKit conversion of `LD-143` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-143 — Section 7.2 says what loading an image does and that \"the kernel caches verified…", path: "tarwin/decisions/ld/ld-143-section-7-2-says-what-loading-an-image-a3cf700b")
enum DecisionLD143Section72SaysWhatLoadingA3CF700B {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 7.2 says what loading an image does and that "the kernel caches verified, relocated-read-only-ready images per train and maps the same physical pages of code and read-only data into every process that loads them", but not how the steps of one process's load are tied to the cache and the memory manager, nor what a step that fails leaves. `ProcessImageMemoryInstaller` (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ProcessImageInstall.swift`) is the `ProcessImageInstaller` (LD-142) of a kernel, one per process over caller-pinned slots that bound the images the process can have open. What only a kernel can supply is behind `ProcessImageProvider`: `find` the framework of a module name with its admission (steps 1 and 2) and the pinned resources of one load (`ProcessImageResources`: file, executable segment, module name, export index, import-address, plan and staging storage, the process's data record), `acquire` and `release` on the image cache under its exclusion, `place` and `unplace` a randomized reservation in the address space (section 13.9), and the machine's `binder`. `open` holds the image's cache instance for the process, so a second process shares the first one's code object and template; a refused admission, records that do not inspect, or no slot or instance gives the resources back and holds nothing, and with no free slot the provider is not asked at all. `install` places the image, reserves its TLS block in a copy of the process's `StaticTLSLayout` (initial reservation for the images of process creation, the late one with `TVISA-RT-0003` afterwards), and binds through `loadBoundProcess`, or `launchExecutable` for the image opened with `openExecutable`, which also stores the entitlement record (section 25.4); only a complete install commits the layout, and any refusal takes the placement back and is named by `lastRefusal`. `remove` undoes it; the TLS layout goes back only when the removed image is the newest installed, since blocks after an older image were laid out from it (the set removes newest first, so a refused load and the end of a process restore it exactly). `close` gives the hold and the resources back. No step scans the process's or the cache's images (free list and installed list are linked through the slots). Tests `ProcessImageInstallTests`, scale `ProcessImageInstallBenchmarks`; inside the loader-memory embedded no-allocation check.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2658, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
