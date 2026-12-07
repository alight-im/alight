import DocKit

/// Exception routing and debugger control in LibTessera's native backend.
@DocPage(title: "Debug exceptions", path: "tarwin/libtessera/debug-exceptions")
enum LibTesseraDebugExceptionsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin routes a synchronous user fault as an exception offer through a fixed lane order: the faulting thread, its process, each ancestor job from nearest to farthest, and finally the system crash handler. LibTessera does not choose or reinterpret that route. It supplies the train-private Debug operations by which the registered debugger service attaches channels to lanes, detaches them, and answers the exact exchange it was offered.
        """#)

        DocText("Capability shape").docHeading(1).tocID("capability-shape")

        DocText(#"""
        `debugBindException(resource:subject:channel:)` has three capabilities and deliberately no mode word. The first handle must name the boot-registered Debug resource. The subject handle's object type selects the lane: Thread, Process or Job. The channel handle is the endpoint whose object the kernel will use for offers. Inspect on the subject proves that the binder may name the object, Write on the channel proves that the kernel may publish offers through it, and the resource proves debugger authority. Rebinding one lane atomically replaces the previous handler rather than leaking a second lane record.
        """#)

        DocText(#"""
        `debugUnbindException(resource:subject:)` removes that lane. Detaching never fabricates an answer for an exchange already in flight. Exchange lifetime remains governed by the open exchange itself, handler destruction and the faulting thread's termination edges; this is what preserves exactly-once ownership when a debugger is replaced or exits at the wrong moment.
        """#)

        DocText("Offer bytes are a strict wire contract").docHeading(1).tocID("offer-wire-contract")

        DocText(#"""
        An exception offer is a channel wire-format version-one event whose ordinal is `TarwinException/offer`. Its channel transaction identifier is the never-reused exchange serial. The body carries the architecture-neutral cause, the lane that received the offer, thread and process kernel-object identifiers, the faulting address, the architectural register snapshot and a frame-pointer backtrace. Exception offers carry no handles.
        """#)

        DocText(#"""
        `ExceptionReport` is a borrowing decoder, not a copy of the event. Its register and backtrace vectors remain valid only while the channel message bytes do. This is deliberate in an allocation-free Embedded Swift surface: a debugger that needs history must copy explicitly into storage it owns, while a debugger that answers immediately pays no hidden allocation or serialization cost.
        """#)

        DocText(#"""
        Canonical validation is exact. The decoder requires the correct ordinal, event flag, interface version and nonzero exchange; the reserved scalar must be zero; a TIR runtime code is admitted only in the combination defined for its cause; the faulting thread and process identifiers must be nonzero; lane kind and lane subject must agree, and a thread or process lane must name exactly the faulting object whose evidence the offer carries; at least one register word must exist; both vector counts must end exactly at the message end; and the handle array passed beside the bytes must be empty. Any violation yields no report rather than a partial diagnosis.
        """#)

        DocText("Exactly-once answers").docHeading(1).tocID("exactly-once-answers")

        DocText(#"""
        `debugAnswerException(channel:thread:exchange:response:)` consumes one open exchange. The thread argument is the immutable kernel-object identifier copied from the offer, not a thread handle. The exchange serial, thread koid and handler-channel object identity must all match the open exchange. Read on the channel is sufficient authority because the channel handle is the capability originally selected by the Debug resource holder; requiring the resource again would confuse binder authority with answer ownership.
        """#)

        DocText(#"""
        The three answers are routing decisions, not UI policy. `unhandled` continues escalation to the next lane. `resumeThread` ends the exception and lets the thread continue. `terminateThread` ends only that thread and is not a crash report. Once any answer is accepted, later answers naming the same serial are stale evidence and fail with `NotFound`; a cross-channel or wrong-thread answer fails the same way without disturbing the real exchange.
        """#)

        DocText("Crash reports are terminal evidence").docHeading(1).tocID("crash-reports")

        DocText(#"""
        `Crash.setReporter` serves a different contract from exception routing. An exception offer is an open exchange a lane can answer; a crash report is terminal evidence produced by the system after routing has ended unhandled, before the process is terminated. Its channel message is therefore an unsolicited wire-format event named `TarwinCrash/report` with transaction zero and no handles. Nothing answers it and nothing may treat it as permission to inspect the dying process after the fact.
        """#)

        DocText(#"""
        `CrashReport` is the borrowing user decoder for that event. It preserves the packed `reason` word exactly as produced while decoding it as either an exception cause or memory termination. The low sixteen bits name the canonical cause and the high sixteen bits carry the TIR runtime diagnostic when the cause has one. This packing is deliberate compatibility with LibTessera's single public reason field; consumers that forward evidence should forward the word rather than reconstructing it from a partial interpretation.
        """#)

        DocText(#"""
        Both decoders expose their register vector as opaque little-endian u64 words because the event itself is architecture-neutral. When the debugger knows the subject is aarch64, `registers.aarch64` gives the contract layout without copying: x0 through x30 in order, then sp, pc and pstate. The interpretation exists only for the exact thirty-four-word snapshot; a shorter or longer vector is another architecture's layout or malformed evidence and is never partially decoded. x31 is not another general-purpose-register alias in this view because the stack pointer is its own architectural word. When the subject is x64, `registers.x64` interprets exactly the twenty-seven-word cross-backend register order: r15 through rdi, the original call number, rip, cs, eflags, rsp, ss, the fs and gs bases, ds, es, fs and gs. When the subject is rv64, `registers.riscv64` interprets exactly the thirty-two-word cross-backend user-register order: pc, then ra through t6 in architecture order, with architecturally-zero x0 absent. The same exact-width rule applies in both cases, so one architecture's snapshot can never be misread as another's. `snapshot(for:)` composes this evidence with the typed architecture of `System.info(.machine)`: it selects exactly one borrowing view for the running machine and returns nil when the vector width is foreign or malformed.
        """#)

        DocText(#"""
        Crash-report validation is canonical in the same way exception-offer validation is: exact ordinal, event flag and interface version, zero transaction and padding, a nonzero faulting-thread identifier, a nonzero whole number of little-endian u64 register words, vector counts that end exactly at the message end and an empty handle array. The register and backtrace vectors borrow the channel bytes. Copying is explicit consumer work, which keeps the common diagnostic path allocation-free and makes the cost independent of how large a legal report becomes.
        """#)

        DocText("Evidence expectations").docHeading(1).tocID("evidence-expectations")

        DocText(#"""
        Tests of this surface must run through the kernel's production exception-control decoder and lane space, not only inspect the words a mock received. Binding, replacement, unbinding, wrong object types, missing rights and unregistered resources must be observed in lane state. Answer tests must consume a live exchange raised by the kernel router. Wire tests must compare the kernel's canonical encoder byte-for-byte through the borrowing decoder and must reject truncation, trailing bytes, lying vector counts, malformed cause/TIR combinations, lane-subject disagreement and handle-carrying messages. Crash-report tests must additionally compare against the kernel's report encoder and parser for every canonical cause, including memory termination and the exact largest channel message. Host decoder tests are strong parity evidence but remain host evidence; they are not native trap acceptance.
        """#)
    }
}
