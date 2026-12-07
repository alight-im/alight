import DocKit

/// DocKit conversion of `PR-047` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-047 — The conformance guest's native Probes cases use probes of their own…", path: "tarwin/decisions/pr/pr-047-the-conformance-guest-s-native-probes-cases-use-d0353e54")
enum DecisionPR047TheConformanceGuestSNativeProbesD0353E54 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The conformance guest's native Probes cases use probes of their own (`conformance/guest/probes/`), not the compiler's test fixtures, so each case's source says exactly what the case checks: `tally.swift` (a scheduler probe over one map of each kind), `guard.swift` (a packet filter that reads the packet), `route.swift` (a packet filter giving each of the four verdicts from its lanes), `deliver.swift` (an endpoint filter) and `record.swift`, compiled once per observing hook with that hook's lane count so the verifier proves each hook's context bound separately. `build.sh` builds `tarwin-probe-build` for the host, compiles every probe per architecture and embeds the text with its entry offset and verified cost; a hook point is armed with that verified cost. The guest has no retired-instruction meter and its trap vectors only report, so the meter stays the case's counter and trap recovery stays with `tests/NativeHitProbe`; native hits are entered on the boot processor acting as each kernel CPU in turn, because the guest's secondary processors have no per-processor identity the port function could read, and concurrency is exercised on the helper frames directly.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        §27.2, §27.3, §34.1
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 380, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
