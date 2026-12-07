import DocKit

/// DocKit conversion of `EX-128` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-128 — The eight grant, picker and interactive-authority calls (LibTessera.md section 14) are…", path: "tarwin/decisions/ex/ex-128-the-eight-grant-picker-and-interactive-authority-calls-42608cdd")
enum DecisionEX128TheEightGrantPickerAndInteractive42608CDD {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The eight grant, picker and interactive-authority calls (LibTessera.md section 14) are one provider, `PresenceCalls`, whose boundary forwards each request to the Presence service. Before forwarding, the kernel proves the Presence handle (type `Presence`; `Grant` for `Grant.request`, `Picker.present`, `Grant.restore`, `Authorization.request` and `Settings.redirect`, `Inspect` for `Grant.list`), the completion port, the target Node of `Grant.request`, and a nonzero `forProcess` as a managed process in the caller's job tree; then that the 32-byte token, the 96-byte picker options, output buffers and names lie in the caller's memory. A capability or setting name is 1 to 4,096 bytes and capability parameters at most 64 KiB. `Grant.release` and `Grant.info` name no Presence and prove only the port.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 31 assigns grants to the Presence service and section 5 keeps their policy out of the kernel, but section 10.1 makes every call a kernel entry and section 9.3.2 requires type and rights checks on every handle before acting. LibTessera names the right for the asking calls (`Grant`) and not for `Grant.list`; listing reads the app's grants and changes nothing, which is what `Inspect` is for, and a Presence carries exactly those two rights. LibTessera bounds neither name: 4,096 bytes is the path limit and far above any dotted capability name, and 64 KiB is the largest channel message (section 16.1) that can carry the parameters to the service. Token validity, the prompt and grant state are the service's and arrive in the completion.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 918, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
