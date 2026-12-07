import DocKit

/// Conceptual guide to devices, power and performance evidence in LibTesseraNative.
///
/// These subsystems are grouped because their correctness depends on typed
/// authority and loss-aware shared-memory evidence rather than on simple
/// synchronous return values.
@DocPage(title: "Devices, power and performance", path: "tarwin/libtessera/devices-power-performance")
enum LibTesseraDevicesPowerPerformanceGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Devices, power and performance monitoring expose machine state whose producer is not the caller. The native backend therefore treats every record as evidence with an owner, a version, a lifetime and a loss rule. It never fills in missing facts from another field, never hides loss and never turns train-private resource authority into an application convenience.
        """#)

        DocText("Device inventory and DeviceKit").docHeading(1).tocID("devices")

        DocText(#"""
        Device enumeration is a variable-length wire protocol. `DeviceInfo` records borrow names, vendor data and capability bytes from the caller's output buffer; the walker validates each record as it reaches it and validates exact length only at the end. Unknown sensor subtypes remain visible as their raw contract value because newer trains can add them, while malformed class enumerants, malformed UTF-8, truncation and trailing bytes are not data.
        """#)

        DocText(#"""
        DeviceKit operations carry explicit object authority. A driver does not become able to use memory, interrupts, DMA apertures or device slots because it knows an integer identity. It receives handles whose rights the kernel checks. Train-private DeviceRoot calls are therefore documented for the DeviceKit manager and test providers, not as public application policy, and LibTessera marshals them without deciding admission itself.
        """#)

        DocText("Streams and buffers").docHeading(1).tocID("streams")

        DocText(#"""
        Stream objects separate format negotiation, buffer ownership and ongoing presentation or capture. A buffer is Memory-backed authority with explicit lifetime; enqueueing it transfers the duty the contract states, and completion or retirement is the only evidence that the duty ended. Format records and turnaround state are decoded exactly because an approximate display or audio format is worse than a refusal.
        """#)

        DocText(#"""
        Ring-backed stream paths exist to avoid one kernel entry per buffer or sample. Shared-memory readers copy fixed records before releasing consumer position. If a producer overruns the consumer, loss is explicit and retried only where the protocol permits; the reader does not skip backwards, invent a missed record or continue after structurally impossible shared evidence.
        """#)

        DocText("Power as a split producer").docHeading(1).tocID("power")

        DocText(#"""
        The power page is one serialized record even though its facts have two owners. The power service owns battery, supply, low-power and draw facts; the kernel's thermal policy owns the thermal band and CPU throttle and stamps time itself. Train-private power calls cross the service boundary as small typed fields, and the kernel substitutes them into the page under its serialized writer. This prevents either producer from erasing the other's facts or lying about freshness.
        """#)

        DocText(#"""
        Wake locks, wake sources, frequency ceilings, sleep and shutdown are authority-bearing operations, not bits in a shared page. Their local validation is limited to impossible wire shapes. Inhibition, device refusal, platform refusal, rollback and wake cause are kernel outcomes and must remain distinguishable; a successful wake is not an error merely because it came through the same result word space as a refusal.
        """#)

        DocText("Performance sessions and samples").docHeading(1).tocID("performance")

        DocText(#"""
        Performance session creation pairs the session with its sample ring in one kernel operation when the ring flag is requested. A one-sided kernel answer is malformed even if both objects happen to exist, and the library cleans up the object it created before surfacing bad state. Counter authority remains explicit: opening, controlling and reading counters are separate operations with their own rights.
        """#)

        DocText(#"""
        A `TPSR` sample ring is a loss-aware byte ring. The reader copies a stable record before validating it, honors producer backpressure by leaving tail unmoved, advances exactly past accepted bytes and invalidates itself after malformed shared evidence. `next` and callback-driven draining are two spellings of the same consumption rule, never two different ownership rules.
        """#)

        DocText("Evidence expectations").docHeading(1).tocID("evidence")

        DocText(#"""
        Tests must cross circular boundaries, fill rings, observe loss, retry after backpressure and reject damaged heads, counts or record bytes. Parity tests use the kernel-side producer or production decoder rather than a second user-side implementation of the same mistake. Scale benchmarks measure the fixed cost of decoding and draining at large monotonic positions because wrap, capacity reduction and cursor arithmetic are behavior, not incidental constants.
        """#)
    }
}
