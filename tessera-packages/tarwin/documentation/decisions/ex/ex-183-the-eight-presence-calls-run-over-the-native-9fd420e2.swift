import DocKit

/// DocKit conversion of `EX-183` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-183 — The eight Presence calls run over the native call context: KernelTaskContext conforms…", path: "tarwin/decisions/ex/ex-183-the-eight-presence-calls-run-over-the-native-9fd420e2")
enum DecisionEX183TheEightPresenceCallsRunOver9FD420E2 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The eight Presence calls run over the native call context: `KernelTaskContext` conforms to `PresenceContext` over a `PresenceCallMachine` (`providers/Sources/TarwinCallKernel/PresenceForward.swift`), whose one hook `forwardPresence(_:words:)` is the route to the Presence service. The kernel resolves every handle the call names and hands the service a `PresenceForward`: the caller's koid and application id, and the koids of the Presence, the target Node (with the rights the caller's handle carries), the brokered process, the picker's start location and the completion port. Each handle is proved again when its identity is taken.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Decision EX-128 leaves the channel to the composition, as EX-162 does for the Devices service. A handle name means nothing outside its process, so only the kernel can tell the service which objects were named; proving again closes the window in which another thread closes or replaces a name between the provider's check and the forwarding.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 973, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
