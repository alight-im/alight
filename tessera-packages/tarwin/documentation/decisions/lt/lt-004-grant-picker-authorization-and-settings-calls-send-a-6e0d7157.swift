import DocKit

/// DocKit conversion of `LT-004` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "LT-004 — Grant, Picker, Authorization and Settings calls send a GrantId as two words (low, high)…", path: "tarwin/decisions/lt/lt-004-grant-picker-authorization-and-settings-calls-send-a-6e0d7157")
enum DecisionLT004GrantPickerAuthorizationAndSettingsCalls6E0D7157 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Grant, Picker, Authorization and Settings calls send a GrantId as two words (low, high) and InteractionToken / PickerOptions by pointer, otherwise following LT-002.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The kernel's Presence boundary (`TarwinKernelCalls.PresenceCalls`) reads exactly these layouts, and `PresenceKernelTests` drives every call through it. A 128-bit identifier cannot be one word, and passing the two halves avoids a user-memory copy on the hot release path; the larger records follow the rule for every other record.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2176, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
