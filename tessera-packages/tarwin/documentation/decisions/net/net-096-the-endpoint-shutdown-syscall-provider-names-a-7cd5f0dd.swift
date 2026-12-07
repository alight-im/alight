import DocKit

/// DocKit conversion of `NET-096` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "NET-096 — The endpoint-shutdown syscall provider names a StreamShutdownTarget boundary instead of…", path: "tarwin/decisions/net/net-096-the-endpoint-shutdown-syscall-provider-names-a-7cd5f0dd")
enum DecisionNET096TheEndpointShutdownSyscallProviderNames7CD5F0DD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The endpoint-shutdown syscall provider names a `StreamShutdownTarget` boundary instead of the hosted `TcpAcceptedStream`: the target reports whether its transport state admits shutdown and applies the requested half close, while `EndpointShutdown` owns handle validation and syscall status encoding. `TcpAcceptedStream` conforms beside its class in `TcpService.swift`, preserving the existing state mapping and hosted object model; the provider itself is compiled by `check-kernel-profile.sh` with no collection, class or concrete connection reference.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin §21.2 requires endpoint operations as kernel objects, and the kernel profile (AC-008, NET-036) allows no class. The provider's wire-independent validation was already allocation-free but could not enter the profile while its context type mentioned the hosted stream class. Splitting object state from syscall encoding keeps one behavior in one place without copying the provider or weakening the object boundary.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1996, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
