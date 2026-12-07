import DocKit

/// DocKit conversion of `PR-054` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "PR-054 — TarwinObserveEntries is a separate adaptation target that refines…", path: "tarwin/decisions/pr/pr-054-tarwinobserveentries-is-a-separate-adaptation-target-that-9e4d97e7")
enum DecisionPR054TarwinobserveentriesIsASeparateAdaptationTarget9E4D97E7 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        `TarwinObserveEntries` is a separate adaptation target that refines `KernelObserverPlatform` with the kernel's boot-time `ProbeDispatcher` and current-CPU answer, and supplies the single `enterProbe` forwarding implementation. `TarwinObserve` itself does not depend on the native-entry module.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        PR-046 requires the architecture port to forward observation probe entry, current helper frame and trap recovery to the one dispatcher, but the observer must remain usable by kernels and tests that do not enter native probes. Keeping the adapter separate prevents every observability client from inheriting the architecture-owned `tarwin_probe_current_frame` link obligation while still making probe integration a linking exercise rather than per-kernel forwarding code.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 387, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
