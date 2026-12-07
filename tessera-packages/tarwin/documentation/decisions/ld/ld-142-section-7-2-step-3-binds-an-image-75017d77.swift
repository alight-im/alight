import DocKit

/// DocKit conversion of `LD-142` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LD-142 — Section 7.2 step 3 binds an image's imports against \"the images already loaded or the…", path: "tarwin/decisions/ld/ld-142-section-7-2-step-3-binds-an-image-75017d77")
enum DecisionLD142Section72Step3Binds75017D77 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision and rationale").docHeading(1).tocID("decision-and-rationale")

        DocMarkdown(#"""
        Section 7.2 step 3 binds an image's imports against "the images already loaded or the frameworks it loads in turn", step 4 registers its tables with the process and step 5 runs initializers in priority order, but the spec does not say in what order a chain of frameworks is loaded, what a load that fails part-way leaves, or how initializers of several images are ordered against each other. `ProcessImageSet` (`tarwin-loader/Sources/TarwinLoader/ProcessImageSet.swift`) fixes it. A process has one set, over caller-pinned storage: its module table (LD-141), its registered tables (LD-139) and its images in load order. Everything that touches memory is behind `ProcessImageInstaller`, which the composing kernel implements: `open` a module by name (admitted through section 7.2 steps 1 and 2, giving its authenticated loader records and module name), give the storage for an image's import addresses, `install` an image with those addresses (placement, mapping, relocation, protections, giving its placement, export index and registration), `remove` an installed image and `close` an opened one. A load walks depth first without recursion: an image's module name is reserved, its imports are scanned, each framework the process does not hold is opened and walked first, and when nothing is missing the image is resolved (RIDL link check), installed, bound under its name at its load bias and registered. So a framework is always complete before the image that imports it, one that two images import is loaded once, and one the process already holds is not opened again. An import chain that returns to an image still loading is `cyclic`; a module the installer does not have is `moduleMissing` and reports `TIR-RT-0200`; a module whose records carry another name than the one asked for is `misnamed`. The chain depth and the number of images are the caller's storage, and exceeding them refuses (`tooDeep`, `full`). A load either completes or leaves nothing: on any refusal the images it installed are withdrawn from the tables and the module table, removed and closed newest first, images opened but not installed are closed, and every image handed to the set (the first included) is closed exactly once; earlier loads are untouched. Initializers are sealed for execution only when the whole load succeeded and are handed out by `nextInitializer(on:)` in load order (dependencies first), each image's by priority; an image whose plan belongs to the other context (process main thread against loading thread) makes the caller wait rather than be skipped. `unloadAll` at process end removes every image newest first. A load costs the images it adds and their imports, not the images the process holds (`ProcessImageSetBenchmarkTests`). Because the set is generic over its installer and Embedded Swift checks a generic body only where it is specialized, `tarwin-loader/embedded-probes` holds one concrete use that `check-loader-core-embedded.sh` compiles with the core. The walk does not use `planEagerImageLoadOrder` (LD-101), which orders a group known in advance; the set discovers the group as it opens it.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2657, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.

        The markdown row has one populated cell after its identifier, so the conversion does not invent a boundary between decision and reason.
        """#)
    }
}
