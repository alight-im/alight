import DocKit

/// DocKit conversion of `DV-084` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-084 — The RISC-V IOMMU backend translates every slot's DMA with first-stage Sv39 and no second stage.", path: "tarwin/decisions/dv/dv-084-the-risc-v-iommu-backend-translates-every-slot-5c0ea8ff")
enum DecisionDV084TheRiscVIommuBackendTranslates5C0EA8FF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The RISC-V IOMMU backend translates every slot's DMA with first-stage Sv39 and no second stage. With process IDs the device context points at a process directory with default-process enabled, so the DMA domain is process 0 and process address spaces for shared virtual addressing are further process contexts, each with its own address-space ID; without process IDs the device context carries the Sv39 root directly. Leaves are user pages with accessed (and, when writable, dirty) set so no hardware update is needed, and a device-write mapping is refused unless the caller holds read authority because the tables have no write-only encoding. The device directory uses the shallowest depth covering the platform's device-ID width and the unit must accept it. Cold start requires the unit off with both queues disabled and never takes over a translating or pass-through unit. Every command batch ends in a fence with read and write drain that is polled to completion by the queue head; a timeout or a latched illegal-command, memory-fault or device time-out error is an uncertain result that keeps the IOVA, process ID or device quarantined, and no batch is queued behind an unfinished one.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §5 mandates the RISC-V IOMMU and §19.4 mandates per-slot domains, synchronous invalidation including device caches, and PASID-bound process tables, without choosing a stage. Neither stage has a write-only encoding, so the second stage offers no exactness; the first stage lets the DMA domain and process contexts coexist under one device context as §19.4(5) requires and leaves the second stage free for assignment to guests (§23). Off is the architectural state that disallows all transactions, which matches the rule that isolation is established before any device runs; pass-through is the state the specification forbids handing to a driver. Polling the head avoids depending on the unit's interrupt wiring. This mirrors DV-082 so composition treats the two architectures alike.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2158, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
