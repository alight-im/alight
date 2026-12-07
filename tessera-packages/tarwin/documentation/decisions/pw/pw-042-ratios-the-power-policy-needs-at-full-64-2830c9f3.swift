import DocKit

/// DocKit conversion of `PW-042` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-042 — Ratios the power policy needs at full 64-bit range (thermalThrottlePercent, the…", path: "tarwin/decisions/pw/pw-042-ratios-the-power-policy-needs-at-full-64-2830c9f3")
enum DecisionPW042RatiosThePowerPolicyNeedsAt2830C9F3 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ratios the power policy needs at full 64-bit range (`thermalThrottlePercent`, the throttle policy's parts-per-billion caps) go through `scaledShare(_:of:scale:)`: one native division when the product fits a word, otherwise restoring long division over the 64 low bits. It is never lowered to a compiler-runtime 128-bit division.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        `dividingFullWidth` lowers to `__udivti3`, which a freestanding kernel image does not have: the conformance guest failed to link as soon as it used the thermal governor. A bounded 64-step loop keeps the result exact for any frequency or window.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1826, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
