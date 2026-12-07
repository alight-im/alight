import DocKit

/// DocKit conversion of `EX-214` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-214 — TarwinChannelCalls is part of the system-call layer's kernel-profile gate on all three…", path: "tarwin/decisions/ex/ex-214-tarwinchannelcalls-is-part-of-the-system-call-layer-eac31f11")
enum DecisionEX214TarwinchannelcallsIsPartOfTheSystemEAC31F11 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinChannelCalls` is part of the system-call layer's kernel-profile gate on all three architectures, and `TarwinArmBootstrap` is part of it on aarch64. `TarwinIPC` and `TarwinIPCChannels` enter that compilation as serialized module interfaces only; their implementations remain held by `tarwin-ipc`'s own gate.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The channel write/read and peek providers are kernel syscall code just as the object, synchronization and kernel providers are, so EX-131's evidence was incomplete while they compiled only in host tests. The first-entry constructor is architecture-specific composition code and cannot be compiled for x64 or rv64. Reusing the IPC module interfaces keeps one implementation owner and one profile owner rather than checking a copy.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 138, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
