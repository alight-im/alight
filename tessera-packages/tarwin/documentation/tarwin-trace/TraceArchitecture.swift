import DocKit

/// Conceptual architecture of Tarwin observability: production sites,
/// canonical shared evidence rings, service consumption and failure rules.
@DocPage(title: "Tarwin observability architecture", path: "tarwin/trace/architecture")
enum TraceArchitecture {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Tarwin observability is an evidence pipeline, not a collection of convenient log statements. A kernel or user producer publishes canonical bytes once; a service validates those bytes before consuming them; export preserves ordering, backpressure and loss accounting end to end. Swift object layout is never part of a shared contract, malformed evidence is never partially interpreted, and a disabled fast path is part of the kernel's performance contract.
    """#)

    DocText("Production boundaries").docHeading(1).tocID("production-boundaries")

    DocText(#"""
    Kernel trace events are produced by `KernelObserver` in `tarwin-trace/observe`. One function exists for each section 28.2 event family: context switch, wake, interrupt, system call, page fault, block I/O, network I/O, fence signal and power state. Scheduler, block, power, security, boot and diagnostic packages adapt their own semantic outcomes through `TarwinObserveSites`; they do not independently invent payloads or categories. A path nobody observes pays the documented compare-only cost where the format permits it.
    """#)

    DocText(#"""
    Kernel log entries are fixed 288-byte records in one self-describing ring shared with the logger service. Per-CPU kernel trace entries are fixed 32-byte records in self-describing page-aligned rings. User trace entries are fixed 256-byte records in canonical TUTR per-thread rings. In every ring the producer side and service side are separate types: the shared tail is untrusted input to the producer, the shared head is untrusted input to the consumer, and counted loss is evidence rather than a hidden statistic.
    """#)

    DocText(#"""
    Performance evidence has the same object-owned shape. A sampling `PerformanceSession` creation returns both the session handle and a read/mappable `TPSR` Memory handle. The session object owns the kernel producer and Memory reference; counter hardware owns only a token, reverse-associated with the object before adoption and withdrawn at stop or destruction. Architecture overflow code therefore never scans sessions or manufactures a side channel: it resolves the token, validates the session and writes canonical sample bytes into the owner-visible ring.
    """#)

    DocText("Evidence and backpressure").docHeading(1).tocID("evidence-and-backpressure")

    DocText(#"""
    A record is consumed only after the complete output derived from it has been accepted. This rule applies to the kernel log ring, per-CPU kernel trace rings, per-thread user rings and per-session performance-sample byte rings. If a Perfetto sink applies backpressure, the shared consumer tail does not move; a later retry revalidates the same stable snapshot. Conversely, once a packet is accepted the tail moves exactly once. This is what makes export replay-free without making the producer trust writable service memory. Kernel log control input follows the same boundary: canonical TKLL bytes are copied out of sender-writable memory before validation and installation.
    """#)

    DocText(#"""
    Rings left without a reader can be marked unattended. An unattended ring keeps its newest evidence by overwriting the oldest record, because boot-failure diagnosis needs the events nearest a panic more than it needs the first events of boot. An attended ring never overwrites unconsumed evidence: a full ring loses the new record and counts that loss. The mode is explicit composition state, not a heuristic.
    """#)

    DocText("Diagnostics").docHeading(1).tocID("diagnostics")

    DocText(#"""
    Section 35 diagnostics are semantic outcomes, not strings printed near a failure. `TarwinDiagnosticReport` carries the exact area and number, a subject and a detail. Its log payload is one fixed parseable spelling under the diagnostic's own category and at the level derived from its mandated response. Build-time-only errors cannot be reported as run-time diagnostics. A consumer accepts a log entry as diagnostic evidence only when category, level and exact payload agree.
    """#)

    DocText(#"""
    Panic evidence follows the same discipline at larger scale. Capture freezes every CPU before reading snapshots, writes registers, backtraces, the kernel-log tail and per-CPU trace tails in canonical order, commits the record in RAM and only then mirrors or resets through platform mechanisms. Validation is streaming and whole-record: malformed tails are absent evidence, not exportable fragments. The newest complete log-tail record must be the untruncated panic-cause record before recovery may export or clear the evidence.
    """#)

    DocText("What is deliberately absent").docHeading(1).tocID("deliberately-absent")

    DocText(#"""
    The package does not contain a global mutable logger, a printf channel, a speculative service process or a policy that silently drops malformed input. Kernel composition supplies clocks, CPUs, pinned storage, memory mappings, interrupt routing and call-table dispatch. Those integration points are explicit precisely because a host-model convenience implementation would not be evidence on a stopped or booting machine.
    """#)
  }
}
