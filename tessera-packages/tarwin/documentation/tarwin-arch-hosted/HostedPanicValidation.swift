import DocKit

/// Conceptual contract of hosted panic and watchdog validation: the boundary
/// between tarwin-panic's production orchestration and the hosted machine's
/// stop, reset and watchdog hardware.
@DocPage(title: "Hosted panic validation", path: "tarwin/arch-hosted/panic")
enum HostedPanicValidation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A panic is the wrong place for approximate hardware semantics. The sequence runs after ordinary kernel invariants have failed, so it cannot tolerate a mock that makes stop delivery instantaneous, a watchdog that needs a running CPU or a reset that preserves memory by accident. `TarwinArchHostedPanic` is the hosted validation port for this boundary: it conforms `HostedWatchdog` to tarwin-panic's `PlatformWatchdog` and composes `HostedPanicHardware` with kernel-owned capture, log, record and dump hooks in `HostedPanicPlatform`.
        """#)

        DocText(#"""
        The division is explicit. The hosted machine owns interrupt masking, invariant-counter time, maskable and non-maskable stop delivery, watchdog expiry and warm reset. tarwin-panic owns the single-owner panic sequence, nested-panic behavior, CPU capture publication and the reset-stage ordering. The kernel composition owns only what hardware cannot know: architectural register capture, the kernel log and trace tails, the section 28.4 record writer and debug-image dump output.
        """#)

        DocText("The watchdog counts machine time").docHeading(1).tocID("watchdog-machine-time")

        DocText(#"""
        `HostedWatchdog` is armed, serviced and stopped through the same operations a hardware driver exposes, but its countdown is the hosted machine counter. Expiry therefore does not depend on a virtual CPU continuing to run or on a host timer thread being scheduled. When the interval elapses the machine itself begins a warm reset and the watchdog returns disarmed, exactly the machine-level behavior the panic design relies on as the final backstop.
        """#)

        DocText(#"""
        The port tests drive tarwin-panic's production `WatchdogServicer`, not the machine methods alone. Service occurs only when the service interval is due and the scheduler-decision counter changes. Suspend uses the hardware stop operation, resume re-arms the countdown, firmware ownership and maximum-interval refusals pass through unchanged, and panic activity never feeds the watchdog. The benchmark measures service cost after small and large service histories because the operation must remain a direct hardware write rather than a scan of past services.
        """#)

        DocText("Panic hardware is real delivery").docHeading(1).tocID("panic-real-delivery")

        DocText(#"""
        `HostedPanicPlatform` forwards `requestStop` and `forceStop` to the hosted machine rather than marking CPUs stopped in software. A maskable stop remains pending behind a victim CPU's interrupt mask; a forced stop is non-maskable and parks the CPU at its next delivery point. This distinction is the core section 30.1 behavior: a CPU spinning with interrupts masked cannot be trusted to answer the first request, yet the panic sequence must still have a bounded path to capture or seal it.
        """#)

        DocText(#"""
        Reset is likewise the machine's warm reset. The reset domain records the cause and preserves its reserved region into the next machine, so tests of the panic record do not depend on copying memory around a simulated reset. When reset returns in the host model, tarwin-panic's halted stage remains meaningful: the hosted CPU really is at the end of the kernel it was executing.
        """#)

        DocText("Kernel hooks stay kernel-owned").docHeading(1).tocID("kernel-hooks")

        DocText(#"""
        `HostedPanicPlatformHooks` is intentionally narrow. It does not expose the machine to record-writing policy and does not expose panic orchestration to the machine model. A composition implements capture, cause publication, record writing and debug-dump writing over its own pinned storage and production modules. The hosted port forwards those calls at the exact points tarwin-panic requests them.
        """#)

        DocText(#"""
        The behavioral test runs production `PanicState` on hosted CPU zero. Capture writes real bytes and frames into a production `PanicCaptureArea`; publication, recording, debug-dump and reset ordering are observed through the hook journal and machine reset state. A separate forwarding test proves the maskable-versus-forced stop distinction against a live secondary hosted CPU. These are composition tests, not duplicates of tarwin-panic's model-level orchestration tests.
        """#)

        DocText("Panic persistence keeps the strict evidence boundary").docHeading(1).tocID("panic-persistence")

        DocText(#"""
        Section 28.4 makes panic persistence a two-sided contract: the dying kernel writes a complete evidence record, and the next boot accepts only evidence whose own format still validates. `HostedPanicStores` therefore captures through tarwin-trace's production record writer into the reset domain's reserved RAM, mirrors the committed record into the hosted firmware error store where one exists, and collects through tarwin-trace's production recovery path after warm or cold reset.
        """#)

        DocText(#"""
        The two stores are deliberately not equivalent validators. Firmware collection follows the Error Record Serialization Table contract, while reserved-RAM collection runs the stricter panic-record evidence validation, including the kernel-log tail's terminal panic record. Tests therefore use shape-valid kernel log records rather than treating arbitrary bytes as evidence. This is the behavioral distinction that proves the hosted store composes the real recovery rules rather than merely preserving bytes across reset.
        """#)

        DocText("Evidence boundary").docHeading(1).tocID("evidence-boundary")

        DocText(#"""
        Hosted evidence proves that the production panic sequence and the hosted machine model compose exactly: stop ownership, interrupt masking, non-maskable delivery, watchdog expiry, capture publication, record ordering and warm reset. It does not prove a physical watchdog's register programming, an SoC's reset propagation time, NMI prioritization or whether a particular platform preserves reserved RAM across every reset shape. Those remain architecture-port and reference-machine acceptance concerns.
        """#)
        DocText(#"""
        The supplemental conformance row `hosted.trace.panic-platform` composes production watchdog servicing and panic orchestration over the hosted hardware edges, including capture, publication, record and dump hook order followed by warm reset.
        """#)
    }
}
