import DocKit

/// Canonical wire formats and validation rules shared by kernel, user and
/// recovery observability evidence.
@DocPage(title: "Tarwin trace wire formats", path: "tarwin/trace/wire-formats")
enum TraceWireFormats {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Every observability wire format in Tarwin is canonical: one semantic fact has one byte representation. Canonicality lets a service validate without trusting the producer, lets two valid copies compare byte-for-byte, and prevents reused padding from becoming a covert channel. The implementation decisions in `tarwin-trace/decisions.md` are the normative design ledger for these choices.
    """#)

    DocText("Kernel records").docHeading(1).tocID("kernel-records")

    DocText(#"""
    A kernel trace slot is 32 bytes: version, kind, reserved zero bytes, little-endian Monotonic time, subject and value. A kernel log slot is 288 bytes: version, category, level, truncation flag, length, zeroed reserved fields, Monotonic time and exactly 256 payload bytes, zero after the message length. Producers publish only whole slots. Consumers reject noncanonical bytes without advancing their tails.
    """#)

    DocText(#"""
    Ring regions are page-aligned and self-describing. Their headers carry version, geometry, CPU identity where applicable, producer head, consumer tail and loss counts. Self-description lets the service prove which CPU a mapping represents instead of trusting the order in which a caller supplied memory objects. Loss counts are monotonic cumulative evidence: export compares them with a service-side high-water mark and emits Perfetto loss presence once for each still-unreported increase, without moving any record tail, while a count regression invalidates the ring input.
    """#)

    DocText("User trace records").docHeading(1).tocID("user-trace-records")

    DocText(#"""
    A user trace record is always written as all 256 bytes. Begin, instant, end, counter and flow records each use only the fields of their LibTessera operation; unused bytes are zero padding and nonzero padding invalidates the record. End carries no name or arguments, counter carries its value without argument bytes, and flow carries its flow identifier and phase without argument bytes. This prevents stale bytes from one event becoming payload in the next.
    """#)

    DocText(#"""
    The TUTR region header carries release-published head, consumer tail and dropped count at fixed shared offsets. The service copies one record into stable storage after acquiring head, validates it, exports or consumes it, and only then releases tail. A writable user producer cannot change evidence between validation and output.
    """#)

    DocText("Performance sample rings").docHeading(1).tocID("performance-sample-rings")

    DocText(#"""
    A performance sample record remains the tightly packed OB-021 format: header, frame PCs and shadow-stack PCs with no trailing padding. Its `TPSR` transport ring is therefore a circular byte ring rather than an array of maximum-size slots. The header is little-endian: bytes zero through three are magic `54 50 53 52`, version one and the maximum record size follow, byte capacity is a power of two from 4,096 through 65,536, producer head is at byte 64, consumer tail at byte 128, samples lost at byte 192, and circular record bytes begin at byte 4,096.
    """#)

    DocText(#"""
    Head and tail count bytes monotonically and are reduced modulo capacity only for storage. A producer publishes head with release ordering after one complete validated record is present; a consumer copies and validates the exact record before delivery and releases tail only after acceptance. A record may cross the circular storage boundary, but length comes only from its validated chain counts. Unused bytes are never part of the record and cannot carry stale PCs into evidence.
    """#)

    DocText("Crash and panic evidence").docHeading(1).tocID("crash-and-panic-evidence")

    DocText(#"""
    Crash reports use a commit-last container with a fixed header, application identity, developer team, register bytes and frame section in exactly that order. The fixed header's identity lengths define following TLV lengths; frame count, stored count and truncation bit must agree; trailing or reordered sections invalidate the report even when its checksum is correct. `validateCrashReport` returns the structured `CrashReportValidation`, and consumers use its bounded accessors rather than duplicating offsets.
    """#)

    DocText(#"""
    Panic records are larger fixed evidence: one mandatory cause TLV, repeating register/backtrace pairs in dense CPU order, then one log tail and one trace tail. Offline or unresponsive CPUs have explicit marker forms rather than fabricated register bytes. Validation proves capture structure and complete tail records before recovery exports or clears the record.
    """#)

    DocText("Kernel log-list control").docHeading(1).tocID("kernel-log-list-control")

    DocText(#"""
    A kernel log list is canonical `TKLL` bytes: version, entry count, the exact `tessera.kernel` subsystem spelling, zeroed reserved bytes and fixed four-byte category/level/action entries. `KernelLog.installListWire` is the kernel application point. It validates and compiles the whole immutable input before taking the log writer, so malformed input changes nothing; a bounded busy refusal leaves the prior list installed for retry; and a successful replacement updates the fixed matrix before publishing the fast-path admission bits. This keeps control input out of the logging hot path without making installation partially visible.
    """#)

    DocText("Validation rule").docHeading(1).tocID("validation-rule")

    DocText(#"""
    Validation is whole-evidence validation. A correct checksum never rescues a semantic contradiction, and a valid prefix never makes trailing corruption partially usable. This rule is repeated in crash reports, panic records, kernel dumps, kernel log lists, user trace rings and the memory map exposed to a debugger because each is evidence used after the machine that produced it may already be gone.
    """#)
  }
}
