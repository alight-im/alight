import DocKit

/// DocKit conversion of `UP-064` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "UP-064 — A hypervisor declaration's availability lifecycle is HypervisorDeclaration: the ABI…", path: "tarwin/decisions/up/up-064-a-hypervisor-declaration-s-availability-lifecycle-is-3b08ee79")
enum DecisionUP064AHypervisorDeclarationSAvailabilityLifecycle3B08EE79 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        A hypervisor declaration's availability lifecycle is `HypervisorDeclaration`: the ABI version that introduced it, the one that deprecated it when it is deprecated, and the first ABI version whose kernel resolves it through the compatibility shim. The initializer admits no lifecycle with deprecation before introduction, a shim without deprecation, a deprecated declaration without a shim version, or a shim fewer than 48 monthly ABI versions after deprecation. `resolution(in:)` distinguishes unavailable, current, deprecated-but-direct and compatibility-shim resolution; every state after introduction still resolves, because deprecation never removes a symbol. Measured: `hypervisor declaration resolution` in `tarwin-update-bench`. Test: `VersioningTests.deprecatedHypervisorDeclarationsResolveDirectlyForFourYearsThenThroughTheShim`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §33.5 applies LibTessera §2.5 to the hypervisor domain. That rule has three states, not the single introduced-or-not test UP-017 first modeled: before introduction the symbol does not resolve, for at least four years after deprecation it keeps resolving in the ABI, and afterwards it resolves through the compatibility shim. LibTessera does not fix the exact month after the minimum at which a symbol moves, so the kernel's declaration of that version is part of the lifecycle and the validator enforces only the four-year floor.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2148, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
