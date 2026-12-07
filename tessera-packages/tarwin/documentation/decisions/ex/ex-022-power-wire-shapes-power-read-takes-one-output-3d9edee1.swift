import DocKit

/// DocKit conversion of `EX-022` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "EX-022 — Power wire shapes: Power.read takes one output pointer (64 bytes, 8-aligned)…", path: "tarwin/decisions/ex/ex-022-power-wire-shapes-power-read-takes-one-output-3d9edee1")
enum DecisionEX022PowerWireShapesPowerReadTakes3D9EDEE1 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Power wire shapes: `Power.read` takes one output pointer (64 bytes, 8-aligned); `WakeLock.acquire` takes six words — kind, reason pointer and length (capped at 64 like other audit strings), timeout, port, key; `Power.scheduleWake` takes deadline, tolerance, port, key. The kernel validates port and entitlement before copying the audit reason out of user memory, so authority precedes user-memory access; the wake-lock handle arrives in the completion, never synchronously.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The spec names the parameters but not the register layout or the reason cap, and WakeLock says only that result0 carries the handle.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 704, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
