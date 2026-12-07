import DocKit

/// DocKit conversion of `TS-135` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "TS-135 — On x64 (X64LazyTiles in tarwin-sched/ports, one per CPU) AMX is the one lazy unit.", path: "tarwin/decisions/ts/ts-135-on-x64-x64lazytiles-in-tarwin-sched-ports-one-5dca9bce")
enum DecisionTS135OnX64X64lazytilesInTarwinSched5DCA9BCE {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On x64 (`X64LazyTiles` in `tarwin-sched/ports`, one per CPU) AMX is the one lazy unit. The tile data's first-use trap (IA32_XFD) is armed exactly when the thread on the CPU has no AMX in its mask, and the tiles are in their initial state whenever that thread has none and inside the kernel after a save: a save writes the thread's tiles to its area with the trap still disarmed and then restores from a per-CPU cleared image, which puts both tile components in their initial state. A first use clears the XSAVE header of the thread's area and disarms the trap; nothing is copied. A restore publishes the mask and, for a thread with AMX, restores its image. The kernel floating-point bracket moves the tiles as a switch does.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        XSAVE and XRSTOR fault when they meet tile data that is not in its initial state while the trap is armed, so the trap can only be armed over initial tiles; putting them there at save also means a thread's first use can never see another thread's tiles and an idle CPU is not held out of deep idle states by tiles nobody owns. The image's header must be clear before the first save because XSAVE updates only its own components' bits and XRSTOR faults on reserved ones. Moving the tiles at the bracket costs one save and one restore of 8 KiB for an AMX thread; it keeps one rule for every unit (TS-133), and kernel code never uses tiles. Tested hosted against a model of those rules (`tarwin-sched/ports/tests/TarwinSchedPortsTests/X64LazyTileTests.swift`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2472, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
