import DocKit

/// DocKit conversion of `GP-061` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "GP-061 — Ember.md section 11 says \"CPU-visible shared events are Tarwin fences\" and \"only the…", path: "tarwin/decisions/gp/gp-061-ember-md-section-11-says-cpu-visible-shared-44d99111")
enum DecisionGP061EmberMdSection11SaysCpu44D99111 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        Ember.md section 11 says "CPU-visible shared events are Tarwin fences" and "only the exact completion of that work may advance the exported fence", and section 12 that export "preserves the same timeline and may reduce rights but never expands them"; neither says which code signals the fence or how a queue's timeline and the fence stay one. The family backend does: `EmberPresentationBackend` gains `eventAdvanced(to:)` (default: nothing), which `EmberPresentationQueue` calls once for each value its shared event reaches, after the event took it, for a completion and for every kind of failure (a device-reported failure, a transport fault at submission, a corrupt completion path, the end of the epoch), so a waiter is never left indeterminate. `EmberExportedPresentation<Base, Fence>` wraps any backend and signals an `EmberEventFence` there; `EmberPresentationQueue.init(context:exporting:lowLatency:)` starts the event at the value the fence holds, so the first frame's point is the fence's next value. A fence that refuses a signal is not signaled again (`fenceLost`): on Tarwin the refusal is `DeviceLost`, where the kernel has already ended every wait (section 22.2), and the client's own view of the event still advances. Submission, a full ring, an empty poll and the compositor's release never reach the fence. The Tarwin fence is `EmberTarwinFence` in the package `ember/ember-tarwin` (`Fence.create` with the event's starting value, `Fence.signal`, `Handle.duplicate` for export, `Fence.wait`), separate from Ember's core so the core stays free of the call surface and compiles for the embedded targets without it.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        22.2; Ember.md 11, 12
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2673, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
