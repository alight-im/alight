import DocKit

/// DocKit conversion of `VM-036` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "VM-036 — tvmm reaches the §23.3 calls through TvmmNativeHypervisor…", path: "tarwin/decisions/vm/vm-036-tvmm-reaches-the-23-3-calls-through-tvmmnativehypervisor-90debde5")
enum DecisionVM036TvmmReachesThe233Calls90DEBDE5 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        tvmm reaches the §23.3 calls through `TvmmNativeHypervisor` (`tvmm/Sources/TVMM/HypervisorCalls.swift`), which encodes the HV-015 word layout itself over a one-method gate (`TvmmCallGate.enter(number:registers:)`, the shape of LibTessera's native gate) and takes only the call numbers and register-word types from `tarwin-syscall`. The interrupt controller word is derived from the architecture. `dirtyLog` reads a range in consecutive calls of at most 64 bitmap words and hands each call's words to the caller before making the next. The binding is checked in `tarwin-hv/tests/TarwinHVPortTests` against the kernel's own call providers.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        The hypervisor ABI is train-private (HV-015), so LibTessera publishes no hypervisor domain and the VMM, which ships in the same train, owns the encoding; the gate keeps VM-031 (no kernel internals linked into tvmm) and makes the Tarwin binding a one-line adapter. Each architecture has exactly one in-kernel controller, so a separate controller parameter could only express refused combinations. The kernel clears dirty bits as it returns them, so words from a completed call must reach the caller even when a later call fails, or those pages would never be copied. The test lives in tarwin-hv because that package's deployment target is the higher one; tvmm still builds on its own.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1901, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
