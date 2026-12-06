import DocKit

/// Performance counters, sampling and Perfetto export as one evidence path.
@DocPage(title: "Counters, sampling and Perfetto export", path: "tarwin/trace/counters-export")
enum TraceCountersExport {
  static let content: [DocNode] = DocContentBuilder.build {
    DocText(#"""
    Performance evidence in Tarwin is not a sideband profilers' registry. A `PerformanceSession` owns explicit counter selections across explicitly named CPUs, samples are architecture-defined evidence, and export is a typed fan-in of kernel and user evidence. The implementation separates machine access from semantic decisions so tests can prove exact behavior without pretending to be a PMU.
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
    `PerfettoTraceEvidence` fairly drains a kernel log ring, per-CPU kernel trace rings and attached user trace rings. Fairness is round-robin and total order is by timestamp where evidence permits. Interned strings, track descriptors, counter tracks and slices are emitted as canonical Perfetto TracePacket bytes. Trusted sequence flags and incremental state are explicit, so a consumer can distinguish a complete ordered stream from one with loss.
    """#)

    DocText(#"""
    Kernel and user rings are not merged by trusting their raw shared memory. User evidence is first copied into stable storage and validated; malformed evidence detaches that ring and emits a loss marker rather than poisoning the whole export. Kernel shared memory is kernel-owned, but consumer tails still move only after output acceptance. Backpressure therefore preserves evidence rather than converting a temporary output stall into silent loss.
    """#)

    DocText("Sample export").docHeading(1).tocID("sample-export")

    DocText(#"""
    `PerfettoPerformanceSampleSeries` is the export half of one session's sample evidence. The transport that delivers samples supplies a stable canonical record snapshot; the series validates that whole snapshot before any output, declares its session track exactly once, and makes backpressure a retry of the same sample rather than consumption. Timestamps cannot regress on the track, so a transport cannot silently reorder evidence after the fact.
    """#)

    DocText(#"""
    Sample PCs are evidence, not symbols. The kernel knows that a frame-pointer chain, shadow stack, SPE, PEBS or IBS capture produced particular addresses; it does not know which image or function those addresses name. Export therefore carries target, backend, counts and every frame or shadow PC as exact hexadecimal annotations in capture order. A future symbol service can resolve them, but the packet itself does not invent names or mappings.
    """#)

    DocText("Loss semantics").docHeading(1).tocID("loss-semantics")

    DocText(#"""
    Loss is surfaced in the same stream as the evidence it affected. Attended producer rings count records that could not enter a full ring. Malformed user evidence emits a Perfetto sequence-level loss marker and detaches only after that marker is accepted: output backpressure retries the marker rather than silently discarding the loss, while kernel-owned malformed evidence remains fail-closed. Export state reports when previous data loss must be cleared. These counters are monotonic evidence, not resettable debugging conveniences, and they survive fair fan-in so the final trace does not look cleaner than the machine actually was.
    """#)
  }
}
