import DocKit

/// DocKit conversion of `FZ-030` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "FZ-030 — The gpu-memory target drives tarwin-gpu's memory validation with one fixture per input…", path: "tarwin/decisions/fz/fz-030-the-gpu-memory-target-drives-tarwin-gpu-s-f17544fc")
enum DecisionFZ030TheGpuMemoryTargetDrivesTarwinF17544FC {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The `gpu-memory` target drives `tarwin-gpu`'s memory validation with one fixture per input: a real job tree, client process and driver handle table, six allocations (three system, three device-local, the last of each never charged), a reservation table, a GPU address space placed inside the first reservation, and a device-local aperture table. Addresses and lengths are one-byte selectors in half device pages around the space, the aperture and the allocation, with a few extreme values, and the model (`GpuMemoryModel.swift`) is checked for the order of refusals only through behavior: a request is refused or admitted, never why. Sparse residency and the queue and fence calls are left to targets of their own.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Sections 13.9 and 22.1 state rules, not an order of checks, so the oracle compares admission and the resulting state, and the refusal reason is only the harness's coverage edge. Half-page selectors make most mutations land on or next to a boundary, where validation errors live, instead of somewhere in 2^64; real job and handle objects keep the charge path the kernel's own instead of a stand-in.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2678, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
