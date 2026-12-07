import DocKit

/// DocKit conversion of `AC-046` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "AC-046 — The guest's System calls cases also compose Log.write and the six trace calls…", path: "tarwin/decisions/ac/ac-046-the-guest-s-system-calls-cases-also-compose-dda0a774")
enum DecisionAC046TheGuestSSystemCallsCasesDDA0A774 {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The guest's System calls cases also compose `Log.write` and the six trace calls (`LogCalls`, `TraceCalls`) over `KernelDiagnosticsContext` on a `KernelDiagnosticsSpace`: one log ring (32 KiB) and one trace ring (64 slots) for the image's one processor in pinned regions of the image, cursor slabs outside them and a 64-byte enable bitmap. The scenarios are the services' other end: they read the rings back through the kernel's own `UserLogReader` and `UserTraceReader` and set category bits in the bitmap by the FNV-1a rule of LT-037, as the trace service would. The machine answers `tessera.trace` for every process while the scenario says so, and records the reader wakes instead of making a service thread runnable, the image having neither. The published System.info page's `maxLogMessageBytes` is now the 4 KiB the provider enforces.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 34.1 wants every call entered with valid and invalid arguments and LibTessera 20.1 defines the rings as shared pages both ends read; the spec does not say how a conformance image without a logger or trace service process enables categories or observes a wake. Reading back through the kernel's own reader layout keeps the wire format, the stamping and the drop-oldest rule under test rather than the image's reimplementation.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 2247, in the ledger section LibTessera on Tarwin (§31, `libtessera/`).

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
