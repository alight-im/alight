import DocKit

/// DocKit conversion of `DV-089` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-089 — A DMA group that shares process address spaces on AMD-Vi is placed in an…", path: "tarwin/decisions/dv/dv-089-a-dma-group-that-shares-process-address-spaces-3e8e2bc4")
enum DecisionDV089ADmaGroupThatSharesProcess3E8E2BC4 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A DMA group that shares process address spaces on AMD-Vi is placed in an `AmdViSharedDomain` instead of a version 1 domain. Its device-table entry turns host translation off (mode 0 with read and write permitted) and points at a guest CR3 table, so every transaction is translated by a processor-format (v2) four-level table selected by PASID: PASID 0, which the entry also selects for transactions that carry no PASID, is a domain-owned table holding the slot's pinned DMA (39-bit input, 4 KiB user leaves), and each further PASID is one process's page-table root. A unit shares only when its extended features report guest translation, PASID 0 for untagged transactions, user/supervisor enforcement and four-level guest tables; `start` then enables guest translation. PASID width is the smaller of the request, the unit's and what the table levels hold: 9 bits with a one-level table, 15 bits with two levels. A processor-format leaf cannot be writable without being readable, so a device-write mapping is admitted only when the caller states the page's contents may be read by the device. `installContext` requires the caller's attestation that the function cannot issue privileged-mode requests, refuses five-level process tables and refuses the domain's own table. A context is retired detach, invalidate, release: the entry keeps a not-present marker until the PASID's translations and table caches are invalidated, and retiring a binding invalidates the domain both with and without the guest flag before the device's cache. Faults in a shared domain report their PASID. The page-request log is not implemented, so every process page a device reaches must be resident and pinned while its context is installed. Register and entry bit positions follow the AMD I/O Virtualization Technology specification as the author recalls it; they are checked only against this package's own model of the unit, written from the same reading, and nothing has run on physical hardware.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin.md §19.4 item 5 and §13.12 require binding a process's page tables to a device PASID where hardware supports it, and §5 requires v2 tables of AMD hardware. On AMD-Vi a PASID translation is a guest translation whose result is then translated by the entry's host table; a domain cannot both give each PASID its own address space and keep a version 1 host table as the DMA space, so the DMA space moves into PASID 0 and host translation is off, which is the arrangement the architecture defines for native shared addressing. Keeping version 1 domains (DV-088) for groups that do not share preserves their exact write-only permission. The supervisor bit of a processor-format entry is honoured for a request that claims privileged mode, and this implementation knows no per-entry control that refuses such requests, so admitting only functions attested not to issue them, and making every domain-owned leaf a user page, is the fail-closed choice. Two table levels bound the kernel memory one domain can pin, as DV-083 does. Issuing both invalidation forms costs one extra command and does not depend on whether a domain-wide invalidation also covers guest entries.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2360, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
