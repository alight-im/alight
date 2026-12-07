import DocKit

/// Conceptual service architecture for Tarwin logging: fan-in, privacy,
/// fault capture ordering and bounded kernel text.
@DocPage(title: "Tarwin system logger", path: "tarwin/trace/logger")
enum TraceLogger {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    The Tarwin logger service turns the kernel's fixed log ring and every CPU's user `Log.write` ring into persistent evidence. `SystemLoggerService` in `tarwin-trace/logger` is the fixed-memory core of that service. It fairly drains both evidence families, normalizes each accepted record into one reusable event box, applies the image's privacy rule exactly once at the persistence boundary, triggers crash-report-style Fault capture before consumption and maintains the bounded text returned by `Log.kernelText(limit:)`.
    """#)

    DocText("Fair fan-in").docHeading(1).tocID("fair-fan-in")

    DocText(#"""
    Neither kernel nor user evidence may starve the other. The service alternates its first candidate after each accepted record and rotates fairly across CPU rings inside the user fan-in. Fairness never means a scan-owned scheduler: the user log format has no producer-side nonempty directory, so an empty scan necessarily inspects each fixed ring once. Every record inspection is bounded, validation is whole-record, and an invalid sequence regression is terminal evidence rather than a recoverable stream position.
    """#)

    DocText(#"""
    User-ring positions commit only after persistence accepts the normalized event. Sink refusal is exact output backpressure, so retrying revalidates the same bytes instead of losing or duplicating them. Transport overwrite is counted from sequence gaps. Because user writers can overwrite one another without making a kernel call, user transport loss is evidence about delivery to persistence, never a security or correctness invariant of the producing thread.
    """#)

    DocText("Privacy is a persistence boundary").docHeading(1).tocID("privacy")

    DocText(#"""
    A user message is private evidence. On a release image the core writes only the canonical `<private>` bytes into persisted output; cleartext never crosses that boundary. On a debug image the service may persist cleartext because debugger access already exposes the machine, but a non-owner viewer still receives `<private>` through `writeLoggerVisibleUserMessage`. Kernel messages are not user-private content and are persisted in cleartext on both image kinds.
    """#)

    DocText(#"""
    Redaction is deliberately not a post-processing pass over stored strings. Once release persistence has accepted cleartext there is no later transformation that can make it private again. Performing the transformation before the sink sees the event makes the security property independent of the database, streaming and archival implementation.
    """#)

    DocText("Fault capture ordering").docHeading(1).tocID("fault-capture")

    DocText(#"""
    A Fault user record requests crash-report-style capture before the record may be consumed. `captureFault` is therefore invoked before the persistence sink, and capture backpressure is part of output backpressure. A capture already accepted for the same ring sequence is remembered per ring while the record remains blocked, so a retry cannot submit duplicate capture work. An immediate capture failure is counted and does not make logging unavailable; capture failure must not turn the logger into a liveness dependency of every process.
    """#)

    DocText("Bounded kernel text").docHeading(1).tocID("kernel-text")

    DocText(#"""
    `KernelLogTextJournal` owns the rolling text history behind `Log.kernelText(limit:)`. Kernel entries are rendered once into complete lines using boot-time seconds, the exact level spelling and lossless `\xNN` escaping for bytes that are not printable UTF-8. The journal is circular in both bytes and line descriptors: when capacity is exhausted it drops whole oldest lines, never a line prefix. A zero line is never rendered as a partial line at the beginning of output, and a nonzero limit returns only complete newest lines. Invalid UTF-8 therefore remains auditable evidence rather than replacement-character loss.
    """#)

    DocText(#"""
    The logger composition validates that the journal can hold the longest possible fixed kernel line before service initialization. Persistence is accepted before journal insertion, so output backpressure remains exact; the capacity precondition makes a later journal insertion failure a configuration impossibility rather than a second competing backpressure channel.
    """#)

    DocText("Composition boundary").docHeading(1).tocID("composition")

    DocText(#"""
    The core does not own IPC, process lookup, databases, time conversion or the crash handler. A kernel-image logger supplies shared memory mappings, scratch storage, the capture operation and the persistence sink. The sink copies event bytes it keeps; the event box is reused immediately after the callback. This separation keeps ring evidence, privacy ordering and machine-independent service behavior testable in fixed memory while leaving service scheduling and storage ownership in composition.
    """#)
  }
}
