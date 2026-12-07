import DocKit

/// Index for Tarwin observability, tracing, diagnostics, export and failure
/// evidence documentation.
@DocPage(title: "Tarwin observability and tracing", path: "tarwin/trace")
enum TraceIndex {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Tarwin observability turns machine behavior into canonical, validated evidence. It covers kernel logs and trace rings, user tracing, diagnostics, performance counters and sampling, Perfetto export, crash and panic records, kernel dumps and remote debugging. These pages describe how the pieces compose; `tarwin-trace/decisions.md` remains the detailed design ledger.
    """#)

    DocText("Subsystems").docHeading(1).tocID("subsystems")

    DocText(#"""
    Start with the observability architecture for producer and consumer boundaries, then the wire-format page for the canonical bytes those boundaries exchange. The logger page explains fan-in, privacy, Fault capture and bounded kernel text; the counters and export page explains performance evidence and fan-in, while the recovery and debugging page explains evidence captured when ordinary services are unavailable.
    """#)

    DocText(#"""
    The central invariant is consistent across all subsystems: bytes shared across privilege, failure or machine boundaries are untrusted until validated as a whole. Producers never trust writable consumer progress, consumers never partially interpret malformed evidence, and output backpressure pauses consumption instead of converting it into uncounted loss.
    """#)
  }
}
