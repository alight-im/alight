import DocKit

/// DocKit conversion of `SE-070` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-070 — On a machine with protection keys, protected data uses HostedKeyedProtectedData in…", path: "tarwin/decisions/se/se-070-on-a-machine-with-protection-keys-protected-data-0ec8d89c")
enum DecisionSE070OnAMachineWithProtectionKeys0EC8D89C {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        On a machine with protection keys, protected data uses `HostedKeyedProtectedData` in `tarwin-security/hosted`: `HostedProtectionKey` is the `ProtectionKeyHardware` port directly, while a small `HostedKeyedProtectedPort` forwards stores through `HostedKeyedMemory` rather than exposing its writable mapping. The port tracks one open page per CPU exactly as the alias form does, and the kernel closes the key once in each CPU's start path with `closeKeyOnCurrentCPU` before protected data is used.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Tarwin section 25.2.1 names PKS and permission overlays as the alternative to per-CPU aliases but not how the hosted machine's fault-modelled keyed memory becomes a `ProtectedMemoryPort`. Forwarding stores through the memory model preserves per-CPU permission faults; the generic direct-memory keyed port cannot represent it because the hosted object never exposes a writable mapping. Tracking the open page preserves the gated writer's one-page discipline even though the hardware key opens the protected run. Tests: `KeyedProtectedDataTests`.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2926, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
