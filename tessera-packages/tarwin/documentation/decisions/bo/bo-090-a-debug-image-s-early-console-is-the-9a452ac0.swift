import DocKit

/// DocKit conversion of `BO-090` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "BO-090 — A debug image's early console is the linear framebuffer tarboot describes in the boot information block.", path: "tarwin/decisions/bo/bo-090-a-debug-image-s-early-console-is-the-9a452ac0")
enum DecisionBO090ADebugImageSEarlyConsole9A452AC0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A debug image's early console is the linear framebuffer tarboot describes in the boot information block. The composed kernel establishes it only after the direct map is installed and before the transition window is dropped: the aperture must be covered exactly by the page-rounded memory-map extents the direct map used, must lie inside the direct-map physical span and must not overlap any extent the map calls usable. Absence of a display, a malformed description or an uncovered aperture is not a boot failure. The move-only console state lives in the unused half of the boot-record page at offset 512 and its address is published in the record; writes are bounded framebuffer stores that allocate nothing and need neither firmware nor the memory map; a raw spin lock excludes simultaneous processors, while a writer that finds the console busy drops its line so an interrupt or panic cannot deadlock against the writer it interrupted. `kernelLog` mirrors each static message and emits a fixed panic line there before using the observation ring. The staging harness's `--debug-console` mode reserves a 640 by 480 format-0 aperture immediately before the panic-record extent, describes it in the block, marks it reserved rather than usable and sets the debug-image security bit; `boot-check.sh` reads the framebuffer and requires the aperture to change from its zeroed reset state where the kernel line begins.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §4.2 gives debug images an early firmware-framebuffer console and §6.6 says the boot information block describes that framebuffer, but neither names the kernel object nor the point at which firmware services are gone. Establishing after the direct map is the first point the aperture can be reached without firmware, while checking it against the memory-map intervals prevents a malformed or hostile handoff from turning display output into writes through a direct-map hole. The record page is image-owned storage rather than an allocation because the console must exist before the allocator and remain usable in panic context. A try-locking write is appropriate because a critical section is one bounded line, never sleeps and is debug output rather than authoritative kernel state; losing a rare simultaneous line is correct, deadlocking the panic or interrupt path is not. Reserving the aperture in the staging memory map models real firmware ownership and proves the allocator cannot hand it out.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1777, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
