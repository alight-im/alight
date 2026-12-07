import DocKit

/// Conceptual guide to performance-counter sessions and sample-ring ownership in LibTessera.
@DocPage(title: "LibTessera performance sessions", path: "tarwin/libtessera/performance-sessions")
enum LibTesseraPerformanceSessionsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A performance session has two separate contracts. The counter calls are kernel operations: creation authenticates the target or the `Debug` resource, start installs a counter selection, read asks for the exact total and stop releases the hardware schedule. Sample delivery is different: once the kernel composition has associated a sampling session with its ring Memory object, reading samples is shared-memory work and must not enter the kernel for every record. Confusing those contracts either makes profiling too expensive or turns untrusted bytes into authority.
        """#)

        DocText("Counter authority").docHeading(1).tocID("counter-authority")

        DocText(#"""
        `performanceSessionCreate` is intentionally scoped. A thread or process session observes only owner-visible execution and cannot count kernel mode. `performanceSessionCreateSystem` is the machine-wide form and requires the `Debug` resource. The rights split remains significant after creation: reading needs read authority, while starting and stopping need write authority. A session handle sent to another process still names the session but is refused there, so possession alone never becomes cross-process observational authority.
        """#)

        DocText(#"""
        `CounterSelection` is a semantic selection, not a hardware control word. The named events are the portable set; `raw` reaches model-specific events without letting user code program enable, privilege or interrupt control bits. LibTessera rejects only selections that can never mean anything, such as counting neither user nor kernel mode or attaching a raw number to a named event. Hardware limits, period bounds and machine availability stay with the kernel because only it can enforce them consistently.
        """#)

        DocText("Paired sampling creation").docHeading(1).tocID("paired-sampling-creation")

        DocText(#"""
        A sampling session begins as a pair, not as a session followed by a separately guessed ring. `performanceSessionCreateWithSampleRing` and `performanceSessionCreateSystemWithSampleRing` set the creation flag above the scope word; the kernel's first result is the session handle and its second result is the independent Memory handle backing that session's canonical ring. Keeping the pairing inside creation is semantic, not convenience: no user bytes or later lookup have to prove which session owns which transport, and a failed creation cannot leave a ring that looks associated with the wrong target.
        """#)

        DocText(#"""
        The two handles have different lifetimes and authority. The session handle starts, stops and reads counting; the ring Memory handle can be duplicated or transferred to the trace service and keeps already produced bytes alive even after counting stops. Its owner-visible rights are exactly duplicate, transfer, read, map and inspect: the transport can move to its consumer, but user authority cannot rewrite or manage away kernel-backed ring memory. Closing one handle is not a substitute for closing the other. LibTessera treats a malformed one-sided kernel answer as impossible producer state and closes any half it received before reporting failure, because partial paired authority must never escape creation.
        """#)

        DocText("Sample records").docHeading(1).tocID("sample-records")

        DocText(#"""
        A sampling session produces canonical variable-length records. Each record carries its format version, the sampling source, exact frame and shadow-chain counts, a Monotonic timestamp, the sampled target and tightly packed nonzero program counters. `PerformanceSample` is a strict borrowing view: it accepts a record only when the exact byte length matches the counts, reserved bytes are zero, the target and every address are nonzero and no trailing bytes exist. Consumers must validate before decoding because the record is evidence crossing a shared-memory boundary.
        """#)

        DocText("The sample ring").docHeading(1).tocID("sample-ring")

        DocText(#"""
        One sampling session has one kernel-backed `TPSR` byte ring. Its header is self-describing: magic, version, maximum record size and power-of-two byte capacity. Producer head and consumer tail are monotonic byte counts, not slot indexes, and records are tightly packed even when a record straddles the circular end. Byte orientation is deliberate: fixed slots would either publish padding or waste most of the ring behind short call chains.
        """#)

        DocText(#"""
        `PerformanceSampleRingReader` is LibTessera's no-kernel-entry consuming end. A step acquires the published head, copies at most one complete record into fixed private scratch, validates that stable copy as a `PerformanceSample`, invokes the consumer and only then releases the shared tail. This ordering is the central correctness rule. Output backpressure retries identical bytes; malformed shared evidence is never skipped or partially delivered; and records cannot be overtaken by later writes because the producer never reuses bytes that remain unconsumed.
        """#)

        DocText("Ownership, loss and replacement").docHeading(1).tocID("ownership-loss")

        DocText(#"""
        The ring bytes do not authenticate their session. The kernel composition must supply the correct Memory mapping and session association; LibTessera validates transport geometry, not provenance. Likewise, one reader is the consuming cursor. If the owner is replaced, constructing a new reader starts at the already released tail, preventing replay without erasing evidence the predecessor never consumed.
        """#)

        DocText(#"""
        Loss is explicit evidence rather than silent absence. When the ring is full or another CPU owns the producer turn, the kernel increments the shared loss count and drops the newest sample. Readers expose that count separately from record delivery so a profiler can distinguish a quiet machine from missing evidence. A full ring recovers only after the owner consumes bytes; it never overwrites unconsumed records to make room.
        """#)

        DocText("Testing expectations").docHeading(1).tocID("testing-expectations")

        DocText(#"""
        Behavioral tests should keep four proofs separate. Creation tests must run through the kernel's production decoder and counter space, observe both result handles on every instruction-set calling convention, inspect the ring Memory handle's type and rights, and prove that plain creation remains the original one-handle shape. Parity tests must use the kernel-side ring producer and compare exact bytes and header geometry. Ring behavior tests must cross the circular boundary, fill the ring, observe loss, retry backpressure without moving tail and reject damaged shared bytes without skipping. Scale tests must sustain many wrapped histories at both small and maximum capacities, because correct ring behavior is defined over monotonic byte positions rather than the initial few records.
        """#)
    }
}
