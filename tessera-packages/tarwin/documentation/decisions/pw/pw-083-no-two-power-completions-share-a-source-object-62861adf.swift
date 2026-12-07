import DocKit

/// DocKit conversion of `PW-083` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PW-083 — No two power completions share a source object: a wake lock's completion names the new…", path: "tarwin/decisions/pw/pw-083-no-two-power-completions-share-a-source-object-62861adf")
enum DecisionPW083NoTwoPowerCompletionsShareA62861ADF {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        No two power completions share a source object: a wake lock's completion names the new WakeLock object's koid, and each wake-alarm slot has a koid of its own, issued when the space is made. `KernelPowerSpace.ownsWake(source:operation:)` tells the kernel which cancelled operations to route to `cancelWake`.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        A port delivers the completions of one source in the order they were reserved. With one source for the whole Power resource a wake due in an hour held back every wake lock handle and every sooner wake on the same port; a test found exactly that.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1867, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
