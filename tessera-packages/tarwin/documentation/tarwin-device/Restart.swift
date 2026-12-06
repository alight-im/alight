import DocKit

/// Conceptual guide to transparent driver restart and device removal: how
/// in-flight work is preserved, why containment precedes replacement, how
/// restart state is handed off and when removal is terminal rather than a
/// restart.
@DocPage(title: "Transparent driver restart", path: "tarwin/device/restart")
enum TarwinDeviceRestartGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Transparent driver restart is a machine-ownership protocol. Its purpose is not merely to start another process; it is to preserve correctly submitted work while proving that the old driver can no longer touch the device. A replacement that starts before containment is not transparency, and a device removal that is represented as a restart is a correctness bug because it makes clients wait for authority that will never return.
        """#)

        DocText("Containment before replacement").docHeading(1).tocID("containment")

        DocText(#"""
        The kernel sequence keeps outstanding requests before fencing the group. Interrupts are then quiesced, MMIO mappings revoked, DMA translations retired and the device reset. Every step is idempotent because hardware acknowledgement can be uncertain. Uncertainty leaves the group fenced and retryable; it never causes an earlier destructive step to be repeated or a later step to begin early.
        """#)

        DocText(#"""
        A replacement lease must name the same inseparable IOMMU group and a strictly newer slot epoch. Epoch comparison is essential: node identity alone is not enough across hot-plug replacement, and process identity alone is not enough across shared-model drivers. Only after the old epoch is contained may block requests replay, network queues resume and stream clients receive their one overrun gap.
        """#)

        DocText("Manager and kernel responsibilities").docHeading(1).tocID("responsibilities")

        DocText(#"""
        The DeviceKit manager decides why and when a replacement is launched. Its orchestration tracks crash, watchdog and IOMMU-fault evidence, consumes the bounded restart budget, applies backoff, owns replacement timers and makes removal commitments inert to late restart answers. The kernel owns the hardware fencing order and the exact lease epoch. Neither side can honestly perform the other's half.
        """#)

        DocText(#"""
        `TarwinDeviceRestart` is the manager-side decision package. `KernelDeviceRestarts` is the kernel-side table. `TarwinDeviceRestartPaths` connects both meanings to real data paths: block commands are replayed in order, network transmission and reception resume once, and display, audio or input streams receive exactly one overrun after state restoration. The split prevents a passing toy queue from being mistaken for production restart evidence.
        """#)

        DocText(#"""
        The manager shell does not interpret raw restart effects piecemeal. `DriverRestartShellExecutor` is the canonical invocation adapter: an event enters the serialized runtime first, only the resulting batch reaches concrete process, kernel, memory, launcher and timer capabilities, and every asynchronous answer re-enters the same serialized edge. Invocation is therefore never confused with completion. Tokened containment and tokened restart-state erasure are invoked exactly once per live attempt, uncertain attempts retry under fresh tokens, replacement timers are armed or disarmed by exact generation, and removal makes late answers inert before they can launch hardware authority.
        """#)

        DocText("Driver updates").docHeading(1).tocID("driver-updates")

        DocText(#"""
        A driver update is deliberately the ordinary replacement path with a distinct stop reason. `DeviceKitDriverUpdateCenter` owns the continuous 100 ms idle point, exact idle-timer generations and exact replacement-completion generations across live nodes. Hot-plug addition admits the node lifetime and removal commitment retires it before the first prepare or stop invocation, so update work cannot appear without supervision or outlive the hardware it names.
        """#)

        DocText(#"""
        `DeviceKitDriverUpdateShellExecutor` is the invocation boundary for that ownership. Installation, outstanding-request, timer and replacement-completion reports enter the center first; only the exact timer arming or replacement start they produce reaches shell capabilities. The returned decision is evidence, not a second work queue. This keeps the section 8.8 rule serialized with process replacement rather than reimplemented by each manager shell.
        """#)

        DocText("Restart state").docHeading(1).tocID("restart-state")

        DocText(#"""
        A driver may carry private recovery state in its bounded restart-state memory object. The store is double-slot: payload and metadata go to the inactive slot, a flush boundary follows, and paired sequence words commit it. Tearing or accidental corruption is detected. The state is not authentication of the driver; the driver is already the trust boundary for its private recovery data.
        """#)

        DocText(#"""
        The manager decides whether state is preserved or zeroed. Zeroing is asynchronous and tokened: replacement start waits for the exact token, an uncertain answer retries the same idempotent erasure, and removal retires outstanding tokens so a late completion cannot launch a driver for hardware that is gone.
        """#)

        DocText("Budgets and diagnostics").docHeading(1).tocID("budgets")

        DocText(#"""
        Restart is bounded. Crash, hang and failed replacement starts consume the same budget, while a manager-ordered exit does not consume it a second time. Termination and watchdog restarts produce the typed driver-restart diagnostic; a DMA fault produces the exact domain-violation diagnostic with group and epoch. Budget exhaustion retires the candidate so matching can consider the next driver rather than restarting one forever.
        """#)

        DocText(#"""
        Diagnostics carry the registry node they concern. This matters during hot-plug churn: a group can survive replacement of the node through which it was first published, and failure attribution must survive that replacement without scanning or guessing from process names.
        """#)

        DocText("Removal is terminal").docHeading(1).tocID("removal")

        DocText(#"""
        Surprise and orderly removal share the same fencing discipline but not the same completion meaning. Once the registry commit proves that the device left the machine, every retained operation completes with device removal, the data path ends and no replacement is awaited. Clients may retry at a higher level if the device appears again, but the old operation generation never resumes silently.
        """#)

        DocText(#"""
        Orderly removal differs only because the driver was asked to stop first and should normally have no outstanding work. The kernel does not depend on that optimism: the same exact completion path handles work still pending when removal commits.
        """#)
    }
}
