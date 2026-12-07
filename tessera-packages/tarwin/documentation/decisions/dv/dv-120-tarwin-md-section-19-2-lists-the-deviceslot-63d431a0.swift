import DocKit

/// DocKit conversion of `DV-120` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "DV-120 — Tarwin.md section 19.2 lists the DeviceSlot operations and DeviceKit.md section 9.2…", path: "tarwin/decisions/dv/dv-120-tarwin-md-section-19-2-lists-the-deviceslot-63d431a0")
enum DecisionDV120TarwinMdSection192Lists63D431A0 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Tarwin.md section 19.2 lists the `DeviceSlot` operations and DeviceKit.md section 9.2 says DeviceKit's library wraps the kernel's device objects, but neither says how a user-space driver treats the two-phase handle inventories or a successful kernel answer whose counts do not describe the handles it published. `NativeDeviceSlot` (`devicekit/tarwin/Sources/NativeDriverKit/NativeDeviceAccess.swift`) is the native proxy for those operations: it asks `mmioRanges` and `interrupts` first for their counts, asks again with exactly that capacity, and adopts the handles only when the total, written count and nonzero entries agree exactly. `allocateVectors` likewise adopts exactly the requested batch or none. If a successful answer is malformed after handles were published, the wrapper closes every handle the answer says were written before throwing; it never uses or leaks part of a batch. `NativeMmioRange.map`, `NativeInterrupt.complete`, `NativeConfigSpace`, power, reset and `firmwareCall` carry the generated selectors' exact scalar arguments. The proxy locally rejects only shape fixed by the wire contract (nonzero byte counts, vector and firmware bounds, aligned 1/2/4-byte configuration access in the 4 KiB extent); rights, slot epoch, aperture bounds, write filtering, power ordering, reset support and service-input counts remain kernel decisions. A local refusal uses invalid-argument status rather than entering the kernel.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The inventory calls publish kernel object handles into the caller before their output copy can be observed, so treating a short or inconsistent success as a partial batch would give the driver ambiguous authority and would leak the rest. Closing what the answer says was published preserves the kernel's atomic-batch contract even when the answer itself violates it. Shape validation is local only where the wire already fixes it; policy must stay in the kernel because a driver cannot be trusted to enforce its own isolation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2712, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
