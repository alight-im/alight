import DocKit

/// DocKit conversion of `AH-001` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AH-001 — tarwin-arch-hosted carries the hosted architecture port as its own target…", path: "tarwin/decisions/ah/ah-001-tarwin-arch-hosted-carries-the-hosted-architecture-port-867bfff3")
enum DecisionAH001TarwinArchHostedCarriesTheHosted867BFFF3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tarwin-arch-hosted` carries the hosted architecture port as its own target, `TarwinArchHostedMachine`, beside the per-OS `TarwinArchHosted` host services. It depends only on `kcore`, conforms directly to kcore's boundaries (`KernelInterruptMask`, `KernelSleepLockBackend`, `KernelRwLockBackend`) and gives higher layers' boundaries the same member shapes without importing them (`HostedCounterSource.sample`, `HostedUserCopy.loadUserByte/storeUserByte/loadUserWord/storeUserWord`).
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 36.1 puts the architecture ports in layer 0 and forbids depending upward; same-shaped members make the later conformance an empty extension in the higher package.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2009, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
