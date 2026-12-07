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
    Ring regions are page-aligned and self-describing. Their headers carry version, geometry, CPU identity where applicable, producer head, consumer tail and loss counts. The kernel log ring and each kernel trace ring also carry a service sleeping indication at byte 256, in zero-reserved header space before the first record page. The service publishes the word before sleeping; publication after a release-published head first reads it and uses one atomic exchange only when a waiter is visible. That waiting word is scheduling state, never ordering evidence: a service whose final scan observes newly published bytes goes back to work even if its store happened after the producer's check. Self-description lets the service prove which CPU a mapping represents instead of trusting the order in which a caller supplied memory objects. Loss counts are monotonic cumulative evidence: export compares them with a service-side high-water mark and emits Perfetto loss presence once for each still-unreported increase, without moving any record tail, while a count regression invalidates the ring input.
    """#)

    DocText("User trace records").docHeading(1).tocID("user-trace-records")

    DocText(#"""
    A user trace record is always written as all 256 bytes. Begin, instant, end, counter and flow records each use only the fields of their LibTessera operation; unused bytes are zero padding and nonzero padding invalidates the record. End carries no name or arguments, counter carries its value without argument bytes, and flow carries its flow identifier and phase without argument bytes. This prevents stale bytes from one event becoming payload in the next.
    """#)

    DocText(#"""
    The TUTR region header carries release-published head, consumer tail and dropped count at fixed shared offsets. The kernel object lifecycle canonicalizes those bytes before either userspace mapping exists and publishes the thread association only after the process and service mappings validate as the same empty geometry. LibTessera then binds the initialized process mapping without zeroing it. The service copies one record into stable storage after acquiring head, validates it, exports or consumes it, and only then releases tail. A writable user producer cannot change evidence between validation and output.
    """#)


    DocText(#"""
    The category-enable bitmap deliberately has no magic, version or self-describing header. Its exact byte length is the Memory object's creation and mapping contract: a power of two from 8 through 16,384 bytes, treated as little-endian 64-bit atomic words on Tarwin's little-endian architectures. `UserTraceEnableObjectLifecycle` zeroes and initializes the backing before any mapping exists; the service's writable mapping and each process's read-only mapping then validate that they cover at least that exact prefix. Category names use the canonical 64-bit FNV-1a hash folded by power-of-two bit count. A set bit is enabling evidence even when categories collide; overlapping reference counts ensure a collision cannot disable a category another recording still selected. Because there is no header, geometry or object type must never be rediscovered from process-readable bytes: the fixed object lifecycle and process association are the authenticity evidence.
    """#)

    DocText(#"""
    The kernel-produced fallback TUTR directory reuses the same magic and version in a different self-describing shape. Its first page packs magic, version and ring count, followed by slot capacity and the 272-byte slot size; ring count and capacity are not aligned 64-bit cursor words. A directory page is followed by one page-aligned ring per CPU. Each ring has head at byte 64, tail at byte 128, lost at byte 192 and slots at byte 4,096. Each slot begins with the kernel-stamped process and thread KOIDs, then embeds exactly the canonical 256-byte user record. Zero attribution is invalid because the syscall path stamps real object identities.
    """#)

    DocText(#"""
    Fallback consumption has the same validation-before-tail rule as a writable per-thread ring, but a different ownership failure class. The bytes are kernel transport evidence, so malformed attribution or a malformed embedded record fails the ring closed rather than being detached as user misbehavior. The kernel producer also rereads the exact attributed slot before release-publishing head. Writer-busy loss and unproven free space increment the ring's lost count; disabled or malformed input does not. The waiting word in the directory is scheduling state only: the service stores it before sleeping, one publishing kernel CPU atomically clears it and owns the resulting wake, and it never participates in record order.
    """#)

    DocText("Performance sample rings").docHeading(1).tocID("performance-sample-rings")

    DocText(#"""
    A performance sample record remains the tightly packed OB-021 format: header, frame PCs and shadow-stack PCs with no trailing padding. Its `TPSR` transport ring is therefore a circular byte ring rather than an array of maximum-size slots. The header is little-endian: bytes zero through three are magic `54 50 53 52`, version one and the maximum record size follow, byte capacity is a power of two from 4,096 through 65,536, producer head is at byte 64, consumer tail at byte 128, samples lost at byte 192, the reader sleeping indication at byte 256, and circular record bytes begin at byte 4,096.
    """#)

    DocText(#"""
    Head and tail count bytes monotonically and are reduced modulo capacity only for storage. A producer publishes head with release ordering after one complete validated record is present; a consumer copies and validates the exact record before delivery and releases tail only after acceptance. A record may cross the circular storage boundary, but length comes only from its validated chain counts. Unused bytes are never part of the record and cannot carry stale PCs into evidence. The waiting word follows the common reader-sleep discipline: the owner or trace service stores it after an empty drain and before one final scan, and only an actual stored sample atomically consumes it. It is scheduling state, never ordering evidence.
    """#)

    DocText("Crash and panic evidence").docHeading(1).tocID("crash-and-panic-evidence")

    DocText(#"""
    Crash reports use a commit-last container with a fixed header, application identity, developer team, register bytes and frame section in exactly that order. The fixed header's identity lengths define following TLV lengths; frame count, stored count and truncation bit must agree; trailing or reordered sections invalidate the report even when its checksum is correct. `validateCrashReport` returns the structured `CrashReportValidation`, and consumers use its bounded accessors rather than duplicating offsets.
    """#)

    DocText(#"""
    The container is at version three. Fixed-header byte seven carries the crash's architecture-neutral cause class: zero for an ordinary synchronous exception, one for an uncorrectable memory error that ended user mappings. Only the memory-error cause appends the memory-error TLV, which holds the nonzero eight-byte physical base of the retired page. Cause and page are one relation, validated as a whole: an ordinary exception must carry no page, a memory error must name one, and canonical validation rejects unknown cause bytes, zero or missing memory-error pages, pages attached to ordinary exceptions and trailing or reordered memory-error sections. Ordinary exception reports keep exactly the section geometry and byte cost the format had before the cause class existed, so the common crash pays nothing for evidence it cannot have. Earlier container versions are not accepted as current evidence, because a consumer cannot tell which cause relation their bytes assert.
    """#)

    DocText(#"""
    The crash handler's transport region is a self-describing `TCRR` circular byte ring. Bytes zero through three are magic `54 43 52 52`; version one and a zero reserved halfword follow. The second header word carries the power-of-two circular byte capacity and the 262,144-byte maximum report size. Producer byte head is at byte 64, consumer byte tail at byte 128, lost reports at byte 192, the service sleeping indication at byte 256, and tightly packed report bytes begin at byte 4,096. Capacity is bounded from one maximum report through 16 MiB.
    """#)

    DocText(#"""
    Reports in the ring are never length-prefixed by a second transport record and never padded to slots: the committed crash container is itself the exact record. The kernel validates the bytes it wrote before publishing head, and the service copies one complete container into fixed maximum-size scratch and validates that copy before delivery. Ring space is circular storage only; monotonic head and tail positions define order. A report may cross the end of storage, but no consumer observes wraparound as a format boundary. Full or writer-busy publication increments lost reports rather than truncating evidence to fit transient free space.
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
