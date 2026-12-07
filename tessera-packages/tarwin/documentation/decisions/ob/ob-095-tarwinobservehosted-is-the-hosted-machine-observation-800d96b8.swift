import DocKit

/// DocKit conversion of `OB-095` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "OB-095 — TarwinObserveHosted is the hosted-machine observation platform: its Monotonic clock is…", path: "tarwin/decisions/ob/ob-095-tarwinobservehosted-is-the-hosted-machine-observation-800d96b8")
enum DecisionOB095TarwinobservehostedIsTheHostedMachineObservation800D96B8 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinObserveHosted` is the hosted-machine observation platform: its Monotonic clock is an injection of the composed kernel's published clock read (ordinarily `HostedTimekeeper.now().monotonic`; never the raw counter, which counts through system sleep), its retired-instruction meter is `HostedCounters.readInstructionMeter`, and probe entry is inherited from `KernelProbeDispatcherPlatform` over the composition's one pinned `ProbeDispatcher`. `probeCPU` requires an executing hosted CPU and treats a hit without one as a composition error rather than silently using CPU zero's running-image slot. Arming the meter remains the kernel's per-CPU boot action through `HostedCounters.armInstructionMeter`; an unarmed CPU reads zero and must not have probes attached.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        OB-094 exposed the meter and `TarwinObserveEntries` supplied dispatcher forwarding, but a hosted kernel still had no conformer to `KernelObserverPlatform` outside tests. Making the platform one reviewed composition object removes the three independent ways a kernel could otherwise diverge: using the raw machine counter rather than the published Monotonic clock, reading the wrong CPU's meter, or dispatching a hit on CPU zero when no CPU is executing. The behavioral test runs the platform on CPU 1 of a two-CPU hosted machine, checks injected-clock advancement, per-CPU arming, user-mode exclusion and kernel instruction counting, and shows CPU 0's meter independent.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2899, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
