import DocKit

/// Performance counters, sampling and Perfetto export as one evidence path.
@DocPage(title: "Counters, sampling and Perfetto export", path: "tarwin/trace/counters-export")
enum TraceCountersExport {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Performance evidence in Tarwin is not a sideband profilers' registry. A `PerformanceSession` owns explicit counter selections across explicitly named CPUs, samples are architecture-defined evidence, and export is a typed fan-in of kernel, user and performance-sample evidence. The implementation separates machine access from semantic decisions so tests can prove exact behavior without pretending to be a PMU.
    """#)

    DocText("Sessions and CPUs").docHeading(1).tocID("sessions-and-cpus")

    DocText(#"""
    `CpuCounters` exposes `withCpuCounters`, which dispatches one mutable machine-counter value for a supplied CPU while machine counters are installed; outside that window it performs no machine access and returns nil. Sessions schedule per CPU, preserve existing counter weights and masks, and fold ownership away exactly when a process is destroyed. A full machine exposes only exhaustion of its real counter resources; test limits do not make a larger machine look smaller.
    """#)

    DocText(#"""
    Overflow handlers receive the counter identifier, timestamp, subject thread or process and the architectural sample basis. The implementation deliberately does not infer a semantic event kind from an architectural counter name. Clock conversion follows the machine's frequency: no conversion multiplies by a missing frequency, because that would silently collapse every timestamp to zero.
    """#)

    DocText("Sampling extensions").docHeading(1).tocID("sampling-extensions")

    DocText(#"""
    Arm Statistical Profiling Extension, Intel Processor Event Based Sampling and AMD Instruction Based Sampling are represented as distinct machine evidence models. Each carries the architectural fields it can honestly provide rather than forcing every machine through one least-common-denominator sample. Precise and imprecise sampling remain distinguishable because conflating them would make performance analysis claim instruction accuracy the hardware did not provide.
    """#)

    DocText("Perfetto fan-in").docHeading(1).tocID("perfetto-fan-in")

    DocText(#"""
    `PerfettoTraceEvidence` fairly drains a kernel log ring, per-CPU kernel trace rings, attached user trace rings, kernel-produced fallback user rings and attached performance-sample rings. Fairness is round-robin and total order is by timestamp where evidence permits. Interned strings, track descriptors, counter tracks, sample-session tracks and slices are emitted as canonical Perfetto TracePacket bytes from one allocator. Trusted sequence flags and incremental state are explicit, so a consumer can distinguish a complete ordered stream from one with loss.
    """#)

    DocText(#"""
    Kernel, user and sample rings are not merged by trusting their raw shared memory. User evidence is first copied into stable storage and validated; malformed evidence detaches that ring and emits a loss marker rather than poisoning the whole export. Kernel shared memory is kernel-owned, and a sample ring is kernel-backed transport memory, so corrupt sample bytes remain fail-closed input rather than producer misbehavior the exporter may isolate. Consumer tails still move only after output acceptance. Backpressure therefore preserves evidence rather than converting a temporary output stall into silent loss.
    """#)

    DocText(#"""
    A canonical per-thread attachment carries the service's typed thread association, not merely a display label. `attachUserTraceThread` receives the boot-unique KOID from thread-creation or adoption state, permits one active ring for that KOID, resolves the association through an indexed fixed-capacity table, and repeats the numeric `thread` annotation on every exported event. Writable ring bytes still never authenticate identity. Detachment withdraws the association and retires its generation; a later ring for the same thread is a new consumer generation rather than a replay or a reused track. The older label-only attachment remains explicit unauthenticated composition rather than being silently treated as typed evidence. `PerfettoTraceRecordingObjects` is the recording-aware directory above that primitive. It validates nonzero thread and Memory-object association identities before publication, refuses duplicate execution streams or object mappings, adopts all published rings when the first recording starts, attaches a newly published ring immediately while any recording is active, and withdraws export attachments when the last recording stops. Overlapping recordings therefore share one thread track rather than duplicating it, and an export-capacity failure rolls the whole recording start back instead of enabling categories for rings nobody drains.
    """#)

    DocText("Sample transport").docHeading(1).tocID("sample-transport")

    DocText(#"""
    One sampling session owns one `TPSR` byte ring. The ring is byte-oriented because sample records are tightly packed variable-length evidence: fixed slots would either publish padding or waste most of the ring behind short chains. Its self-describing page-aligned header names the canonical maximum record size, a power-of-two byte capacity, monotonic byte head and tail, and a loss count; records occupy circular bytes after the header and may straddle the end of storage without becoming two records.
    """#)

    DocText(#"""
    The producer copies a claimed record into still-unpublished ring bytes, validates those exact bytes as one complete canonical record, serializes authorized session-overflow samples through private scratch, and publishes head only after every valid byte exists. Process and system sessions can overflow on several CPUs, so admission is one bounded atomic writer word: a colliding or full sample is counted as loss rather than making counter interrupt handling wait or overwriting unconsumed evidence. The consumer copies the next record into stable private memory after acquiring head, validates it again, and moves tail only after delivery. Backpressure therefore retries identical bytes. A `TPSR` ring also carries the common reader sleeping word at byte 256. The owner or trace service stores it after an empty drain and before its final scan; only actual sample publication atomically consumes it. The counter-overflow bridge reports the consumed indication together with the session token and owner through a bounded wake-routing callback, so interrupt code never rescans session state to decide whom to wake and malformed or inadmissible samples never consume a waiter.
    """#)

    DocText(#"""
    A session asks for this transport by setting the sampling bit in the `PerformanceSession.create` scope word. A successful creation returns two handles: the session in the first result word and the `TPSR` Memory object in the second. The Memory handle carries duplicate, transfer, read, map and inspect rights, never write or manage rights, so the owner and trace service can map and forward consumable evidence without gaining control of the kernel producer's transport. A creation that cannot install both handles publishes neither, and a kernel without a memory-composition sampling endpoint fails the creation bounded as resource exhaustion rather than making an unexportable session.
    """#)

    DocText(#"""
    The object record owns the persistent producer and a kernel reference to that Memory object. Starting the session publishes its hardware token into a direct-mapped token-to-session index before any CPU can adopt the counter; stopping or destroying the session withdraws exactly that token generation. The counter interrupt therefore resolves a token in bounded arithmetic, takes the same nonwaiting object exclusion a system call uses, selects the statistical-extension or interrupted-PC backend, validates target scope and writes through the persistent producer. Destruction drops that producer before releasing the kernel Memory reference. A user handle can keep already-published bytes alive afterward, but no new kernel write can appear in a destroyed session's ring.
    """#)

    DocText("Interrupt bridge").docHeading(1).tocID("interrupt-bridge")

    DocText(#"""
    `performanceCounterOverflow` is the one architecture-port join between the PMU and session sampling. The machine owns counter exclusion through `withCpuCounters`; the counter space owns token lookup, object admission and transport writes. The bridge runs the CPU's overflow acknowledgment once, serializes every token and optional statistical-extension sample while the interrupted context is still present, and returns an exact partition of stored, non-sampling, invalid, writer-busy and ring-full outcomes. It never scans sessions, allocates or waits: contended and full transports become explicit sample-ring loss, while a zero report tells the architecture that the interrupt was not recognized counter evidence.
    """#)

    DocText("Interrupt chain capture").docHeading(1).tocID("interrupt-chain-capture")

    DocText(#"""
    Frame-pointer decoding is not improvised inside each architecture port. `PerformanceFrameWalker` carries the exact aarch64, x64 or rv64 record layout, the interrupted context's exact stack range, alignment validation, signed-offset arithmetic and a strict monotonic caller-link rule. A zero link ends the chain only after the outermost return PC; unreadable, misaligned, zero-PC or regressing bytes truncate before that frame can become evidence. `PerformanceReturnStack` likewise interprets the canonical newest-to-older shadow topology inside its own exact range and stops at the sample format's chain cap. Architecture-specific restore tokens and control entries are filtered by the nonfaulting architecture reader rather than being reinterpreted as return PCs.
    """#)

    DocText(#"""
    `KernelCounterInterruptLanes` is the fixed scratch ownership beneath that capture: one cache-line-isolated maximum-record lane per CPU in pinned memory, established outside the interrupt path. `performanceCounterOverflowWithWalkers` joins exact lane selection, canonical thread/process/system scope membership, validated frame and return-stack iteration and the OB-141 bridge after an architecture decodes its live trap frame. The port supplies only the facts it owns, namely the interrupted target, process and PC, initial frame pointer, stack ranges and nonfaulting word readers. A CPU without a lane is composition damage, so the wrapper does not acknowledge the PMU; consuming the interrupt anyway would destroy the very evidence the kernel is required to preserve.
    """#)

    DocText("Sample export").docHeading(1).tocID("sample-export")

    DocText(#"""
    `PerfettoPerformanceSampleRing` joins that transport to `PerfettoPerformanceSampleSeries`. The series validates the stable snapshot before any output, declares its session track exactly once, and propagates output backpressure into the ring so the shared byte tail does not move before the complete packet is accepted. Timestamps cannot regress on the track, so a transport cannot silently reorder evidence after the fact. `PerfettoTraceEvidence` attaches these rings through fixed tokenized sample slots beside user slots; detachment retires a generation and track permanently, and the dense active-source list keeps empty reserved capacity out of every export step. `announceWaiting` is the service's coordinated sleep boundary: after a drain reaches empty it publishes the sleeping words of the kernel log, every CPU trace ring, every active fallback user directory and every active sample ring by traversing only active sources, then the service performs one final empty scan before sleeping. Writable per-thread user rings do not participate because their producers make no kernel call and cannot wake the service; their polling or deadline policy remains an explicit service-composition decision.
    """#)

    DocText(#"""
    Sample PCs are evidence, not symbols. The kernel knows that a frame-pointer chain, shadow stack, SPE, PEBS or IBS capture produced particular addresses; it does not know which image or function those addresses name. Export therefore carries target, backend, counts and every frame or shadow PC as exact hexadecimal annotations in capture order. A future symbol service can resolve them, but the packet itself does not invent names or mappings.
    """#)

    DocText("Loss semantics").docHeading(1).tocID("loss-semantics")

    DocText(#"""
    Loss is surfaced in the same stream as the evidence it affected. Attended producer rings count records that could not enter a full ring. Before exporting another record, each kernel, user or sample ring wrapper compares that shared monotonic count with its export high-water mark; the first unreported increase emits Perfetto's sequence-level `previous_packet_dropped` marker, and the high-water mark moves only after the sink accepts the marker. One marker is presence evidence for the increase because that Perfetto field is Boolean rather than quantitative; the exact cumulative counts remain live ring evidence. A temporary output stall therefore retries loss instead of silently discarding it, while a count regression is invalid shared evidence. Malformed user evidence emits the same marker form and detaches only after acceptance; kernel-owned malformed evidence remains fail-closed. These counters are monotonic evidence, not resettable debugging conveniences, and they survive fair fan-in so the final trace does not look cleaner than the machine actually was.
    """#)

    DocText(#"""
    Fallback user rings need attribution-aware tracks. Because one kernel-produced per-CPU ring interleaves threads, its ring cannot be one Perfetto slice track. The exporter uses the kernel-stamped thread KOID as the service-wide track identity and annotates every event with process and thread KOIDs. The intern table is bounded and shared by all fallback rings of one output stream, so migration between CPUs does not split a thread's slices and evidence input cannot create unbounded exporter metadata. A thread or counter declaration is retired only when the output accepts it; backpressure retries exactly the missing declarations and never moves the ring tail early.
    """#)

  }
}
