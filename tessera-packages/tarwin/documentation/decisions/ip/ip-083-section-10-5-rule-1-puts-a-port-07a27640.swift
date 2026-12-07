import DocKit

/// DocKit conversion of `IP-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-083 — Section 10.5 rule 1 puts a port's rings \"in a Memory object shared between the process…", path: "tarwin/decisions/ip/ip-083-section-10-5-rule-1-puts-a-port-07a27640")
enum DecisionIP083Section105Rule1Puts07A27640 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Section 10.5 rule 1 puts a port's rings "in a Memory object shared between the process and the kernel" and does not say how the kernel holds them. `PortRingPins` (`tarwin-ipc/ring-memory`, module `TarwinIPCMemory`) is the memory manager's side of `PortCallMachine.pinPortRing` and `unpinPortRing`. Choices: (1) the pin commits every page of the range, makes each private to the object and pins its frame with `MemoryComposition.pinObject`, so the pages stay through decommit, resize, reclaim and the close of every handle, and the object's destruction waits for the release; (2) the frames are mapped, in page order, at consecutive pages of a window of kernel addresses the composition sets aside, because rings are at least three pages and their frames are wherever the memory manager has them; the window is given out in power-of-two runs of pages by a buddy allocator whose records are one per window page, so neither a pin nor its return searches; (3) a page holds one port's rings: pinned pages are entered in a hash keyed by object and page, kept in the window-page records, and a range that touches one is refused, also while its release has not been drained; (4) `unpinPortRing` may run from the timer tick, so `release` only marks the pin with a compare-exchange and pushes it on a lock-free list; the memory worker's `drain` unmaps every released range, settles the unmapping on every processor once, and only then unpins the frames, frees the window runs and reuses the slots; a token carries the slot's use count, so one released twice or kept from an earlier use changes nothing; (5) refused with InvalidArgument (1): no bytes, or an offset not at a page; OutOfRange (6): a range not inside the object; BadState (23): an object that is not bound, is device or firmware memory, may not be written (sealed), or has a page that is still a file's cache page once pinned; AlreadyExists (21): a page of the range holds a port's rings; OutOfMemory (30): no free pin, window run, translation table or frame; a refusal leaves nothing pinned or mapped; (6) the architecture supplies `PortRingMapping` (map one page read-write and never executable, unmap a range, settle), C-convention callbacks with a context word like `LargeMappingPlatform`, and the kernel supplies `PortRingMemoryGate` (run in the memory serialization; wake the worker).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Rings must be one run of kernel bytes for the port's whole life while the process's Memory object keeps frames that are not contiguous, and a port can be destroyed where the memory manager cannot be entered. A file's cache pages are refused because the kernel writes completions with no thread of the process running, where a pager cannot be waited for. `PortRingPinTests` (the kernel's bytes are the object's over scattered frames, zero pages, clone copy, overlap, refusals, exhaustion, partial mapping failure, window coalescing, stale tokens, concurrent releases, retire-then-destroy order) and `PortRingPinBenchmarkTests` (16 against 8,192 standing pins; 3-page against 96-page standing rings).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2544, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
