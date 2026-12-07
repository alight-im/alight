import DocKit

/// DocKit conversion of `DV-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-083 — The VT-d scalable-mode backend keeps each slot's DMA domain in second-level tables…", path: "tarwin/decisions/dv/dv-083-the-vt-d-scalable-mode-backend-keeps-each-27c39e4f")
enum DecisionDV083TheVtDScalableModeBackend27C39E4F {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The VT-d scalable-mode backend keeps each slot's DMA domain in second-level tables (39-bit, 4 KiB leaves) reached through the PASID entry used by requests without a PASID (RID_PASID 0), and binds process address spaces for shared virtual addressing as first-level, user-privilege-only entries on further PASIDs, all tagged with the domain's own ID. Admission is by capability, not by the version register: scalable mode, second-level translation, queued invalidation, three-level walk, read/write draining, no write-buffer flushing and no caching mode. Invalidation uses only the queue, with 256-bit descriptors; every batch ends in a wait descriptor that stores a per-batch token to kernel memory and is polled to completion, and a timeout or a latched queue, completion or device time-out error is an uncertain result that keeps the IOVA, PASID or requester quarantined. A domain's PASID space is capped at 15 bits. Faults are reported raw and attributed by requester rather than by reason code.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §5 mandates VT-d 3.0 scalable mode and §19.4 mandates exact per-slot domains, synchronous invalidation including device caches, and PASID-bound process tables. Unlike SMMUv3 (DV-082), scalable mode selects the translation type per PASID, so the DMA domain can keep second-level tables, whose separate read and write permissions express a device-write-only buffer exactly, while process tables still attach as first-level. The capability bits are what the code depends on, and emulated units report scalable mode under older version numbers. Scalable mode requires queued invalidation, and only a wait descriptor proves that a device answered its device-TLB invalidation. A one-page PASID directory (512 tables of 64 entries) needs no contiguous multi-page allocation in the table-memory contract and still allows 32,768 process bindings per group; the kernel, not the driver, chooses PASIDs. Because the kernel writes every structure valid or empty, any fault of a bound requester is the device reaching outside its domain, which makes attribution independent of the growing reason-code space.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2085, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
