import DocKit

/// DocKit conversion of `IP-101` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "IP-101 — Boot-service registration refuses a process or endpoint object identifier already held…", path: "tarwin/decisions/ip/ip-101-boot-service-registration-refuses-a-process-or-endpoint-5de59b1e")
enum DecisionIP101BootServiceRegistrationRefusesAProcess5DE59B1E {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Boot-service registration refuses a process or endpoint object identifier already held by a live registration as `conflictingObject`, independently of duplicate service names. Endpoint consumption retires reverse discovery exactly once but not object-identity ownership: the consumed end remains on the table's endpoint chain as hidden ownership evidence until withdrawal, so a broken composition cannot register the still-live object again. `BootChain` proves before starting anything that the registry has room for the whole validated wiring, and early-boot failure outcomes carry the exact resolution failure/entry, startup-write outcome or registration outcome for the boot-fatal record.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Kernel object identifiers are unique, but sections 6.1 and 11.2 do not say how the boot registry answers a composition that violates that fact. Accepting one would make process/endpoint death attribution ambiguous; treating consumption as destruction would be wrong because the startup message now carries the same live end. Capacity is fixed boot composition data, so proving it before the first channel pair is smaller and more exact than rolling back a half-published chain; exact outcomes are mechanism evidence, not new policy. Tests: `BootServiceTableTests.testObjectIdentitiesCannotRegisterTwice`, `BootChainTests.testRegistryTooSmallStartsNothing`, and the exact-resolution/write outcomes in `EarlyBootTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 3091, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
