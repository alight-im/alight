import DocKit

/// DocKit conversion of `SE-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "SE-061 — tessera.power.wake and tessera.power.wakelock (TW-038) are bits 10 and 11 of the kernel…", path: "tarwin/decisions/se/se-061-tessera-power-wake-and-tessera-power-wakelock-tw-1eafc890")
enum DecisionSE061TesseraPowerWakeAndTesseraPower1EAFC890 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `tessera.power.wake` and `tessera.power.wakelock` (TW-038) are bits 10 and 11 of the kernel entitlement mask (`KernelEntitlement.powerWake`, `.powerWakeLock`; the same bits in `TarwinObject`'s `TarwinEntitlement`, whose specified mask grows to twelve bits). `kernelEntitlementTranslation` reads both names from a signed note in any image profile. The decisions are `wakeSourcePermitted` (a timer armed as a wake source and `Power.scheduleWake`) and `systemWakeLockPermitted` (a `Cpu` or `Network` `WakeLock`), each over the signed mask intersected with the job ceiling; which lock kinds ask the second stays in the power calls, which already choose between the entitlement, front-most and audio evidence.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 25.4 lists the names and is silent on bit positions, which are kernel-internal train state; the next free bits keep every earlier assignment. No profile restriction is stated for either name, so none is applied. Until this, a signed note carrying either name set no bit and the object layer's valid mask would have dropped one, so the timer and power checks could only be answered by test hosts (tests `testPowerNamesGrantWakeSourcesAndSystemWakeLocksSeparately`, `EntitlementParityTests`; the translation's cost is covered by `ScaleBenchmarkTests`).
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2521, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
