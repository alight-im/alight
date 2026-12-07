import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/tarwin-ipc/ring-memory/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "tarwin-ipc/ring-memory", path: "tarwin/ipc/ring-memory/operator-contract")
enum TarwinIpcRingMemoryOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `TarwinIPCMemory`: a port's rings over the kernel's memory manager (Tarwin
        §10.5 rule 1, "in a Memory object shared between the process and the
        kernel"). It is what a composing kernel's `PortCallMachine` (in
        `tarwin-ipc/kernel`) forwards `pinPortRing` and `unpinPortRing` to; it is a
        package of its own because neither `tarwin-ipc` nor its kernel join depends
        on `tarwin-mm`.

        - `PortRingPins` (`Sources/TarwinIPCMemory/PortRingPins.swift`) pins a range
          of a `TarwinMM` Memory object (every page committed, private to the object
          and unmovable) and maps its frames, in order, at consecutive pages of a
          window of kernel addresses, so the port has its rings as one run of bytes
          wherever the frames lie. `pin` and `drain` run in the memory worker;
          `release` runs in any context and only marks the pin. `drain` takes
          released ranges out of the window on every processor before it unpins a
          frame.
        - `PortRingMapping` is the three operations the architecture supplies for
          the window (map a page, unmap a range, settle on every processor).
        - `MemoryPortRings` joins the pins to a kernel's memory serialization
          (`PortRingMemoryGate`) and has the two functions of `PortCallMachine`.

        A composing kernel supplies: pinned storage for the slots (one a ring-backed
        port), the index, one `PortRingWindowPage` and one bucket a window page; the
        window (a range of kernel addresses nothing else uses; a pin takes its pages
        rounded up to a power of two, so the largest rings, 4,096 + 2 × 65,536 × 128
        bytes, take 8,192 pages of 4 KiB); the frame memory's physical base; and the
        mapping. Its memory worker calls `drain` when `memoryNeedsDrain` woke it,
        before `MemoryComposition.reclaimRetiredBindings`.

        Decision IP-083 records the choices. `check-embedded.sh` compiles the module
        with its dependencies as freestanding Embedded Swift without allocation for
        the three targets.

        ```sh
        nice -n 10 swift test -j 2 --filter 'TarwinIPCMemoryTests\.PortRingPinTests'
        nice -n 10 swift test -c release -j 2 -Xswiftc -enable-testing \
          --filter 'TarwinIPCMemoryTests\.PortRingPinBenchmarkTests'
        ```

        The benchmark times one pin + release + drain of a three-page range beside
        16 and beside 8,192 standing pins, and beside 3-page and 96-page standing
        rings; the cost must not grow with either (about 570 ns in all four on the
        x86-64 build host).
        """#)

        // tarwin-operator-conversion-source-end
    }
}
