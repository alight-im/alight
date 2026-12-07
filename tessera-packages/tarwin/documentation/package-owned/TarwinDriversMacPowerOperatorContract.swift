import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/mac-power/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "mac-power", path: "tarwin/drivers/mac-power/operator-contract")
enum TarwinDriversMacPowerOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Swift 6.2, macOS 26. `MacPowerHost` reads IOPowerSources and ProcessInfo and
        observes IOPS changes on the main run loop, thermal/low-power notifications,
        and the root power domain's sleep/wake lifecycle. Root-domain registration
        supplies the vetoable idle-sleep question, non-abortable will-sleep, early
        power-on, completed power-on and idle-sleep cancellation; NSWorkspace
        willSleep/didWake is only the fallback when root registration is unavailable.
        Construct/start/stop/refresh it on the main actor. Observation starts and
        publishes immediately by default. `stop()` removes notifications, deregisters
        root power observation and invalidates the IOPS run-loop source. Sampling
        closures, notification centers and the root-power factory are injectable for
        tests; normal use reads the real APIs.

        `MacPowerDriver` depends on `../../tarwin-power`. Supply a fresh pinned,
        4096-byte-aligned 4096-byte page to its failable initializer. It uses the actual
        `PowerPageWriter` to publish LibTessera §18.1 PowerInfo before `onPublished`.
        Keep that page alive for the driver's lifetime and give clients only read-only
        mappings after first publication; no page mapping authority is implemented here.
        Driver receive calls and callbacks must be serialized by the owner.

        Thermal values map to `TarwinPower.ThermalBand` nominal/fair/serious/critical.
        Unknown future host thermal states become critical. The driver starts critical
        until a valid environment frame arrives. The first present internal battery is
        selected for PowerInfo; otherwise the first present UPS is used. Any present
        source on AC reports externalPower=Mains (4); IOPS does not reliably identify
        USB/wireless/dock charging here. Percent is 0…100 or UInt32.max for unknown/no
        battery. State is Unknown=0, Discharging=1, Charging=2, Full=3, NotCharging=4.
        Full comes from IOPS `Is Charged` rather than a rounded percent, since a
        battery can validly be charged below 100 percent. Time-to-empty is published
        only while discharging and not charging; time-to-full only while charging.
        Those minutes are converted to nanoseconds, and unknown, unlimited or invalid
        estimates are zero. Unrecognized IOPS source types are ignored rather than
        inventing a battery.

        drawMilliwatts is the measured magnitude of instantaneous power through the
        selected battery or UPS, computed from the IOPS `Current` (falling back to
        `Amperage`) and `Voltage` milliamps/millivolts: the discharge rate while
        discharging, the charge rate while charging. It is zero when either
        measurement is absent or invalid, when the flow is zero, or when no battery or
        UPS is selected; it is never synthesized. Power beyond UInt32.max milliwatts
        clamps. cpuThrottle and gpuThrottle remain zero: macOS exposes no measured
        per-processor throttle percentage here, and none is invented.

        If IOPS reports no present sources, host publication contains one online Mains
        source. Source IDs are snapshot-local. Full snapshots replace prior sources,
        so battery removal cannot leave stale slots behind. Snapshots support up to 32
        sources; host truncates beyond that. No-battery VM tests also exercise the real
        IOPS query, not only a fixture.

        Sleep/wake frames call `onSystemEvent` for the power service. `.sleep` is the
        root domain's non-abortable will-sleep transition, `.willPowerOn` is early
        wake before most hardware is usable, `.wake` is completed power-on, and
        `.sleepCancelled` means a vetoed idle-sleep attempt did not proceed. A
        completed-power-on frame also refreshes sources and environment. TarwinPower's
        `SystemSleep` requires a topology, policy lock, armed wake token, and platform
        park transaction; it exposes no safe host-notification hook. We deliberately do
        not fake those prerequisites or call suspend from a macOS notification. The
        composition/power service must connect these events to its policy.

        `MacPowerHost.permitsIdleSleep` is the synchronous host-policy answer to the
        root domain's idle-sleep question. Its default allows sleep, preserving normal
        macOS behavior. Return false only while the hosted machine's own policy cannot
        tolerate host idle sleep; `MacSystemPowerController` then uses
        `IOCancelPowerChange`, otherwise it uses `IOAllowPowerChange`. Non-abortable
        will-sleep is always acknowledged after the transition has been published to
        the power wire, never silently left for the 30-second timeout.

        `MacPowerHost.assertions` is the central owner of the process's proactive
        IOKit power assertions. While the hosted machine policy requires continuity,
        `setActive(true, kind: .userIdleSystemSleep)` prevents automatic user-idle
        system sleep without preventing lid close, explicit user sleep, low-battery
        sleep or thermal sleep. `.userIdleDisplaySleep` additionally keeps the display
        from dimming for user idleness while scanout is active. These are alternatives
        to repeatedly vetoing the idle-sleep question, not a way to override the user
        or hardware safety policy. State changes are idempotent; creation failure
        leaves no assertion, release failure keeps the exact assertion identifier
        tracked for a later retry, and `stop()` releases every owned assertion. Keep
        policy arbitration above this host object rather than taking competing
        assertions in independent components. `MacDisplayScreenService` in
        `../mac-display` uses this boundary for `.userIdleDisplaySleep` exactly while
        a physical hosted scanout output exists; pass the shared controller from the
        host composition rather than letting display code construct competing IOKit
        assertions.
        """#)

        DocText("Family 3 wire format").docHeading(1).tocID("family-3-wire-format")

        DocMarkdown(#"""
        Uses HostedDeviceWire from `../mac-hid`: 32-byte TWHD header, version 1, family 3,
        little-endian integers. Header timestamps use `HostClock.monotonicNanos()` (Mach
        continuous epoch including sleep). Sequence increments per host frame. Driver
        ignores stale timestamps, unknown kinds, invalid outer frames, malformed payloads
        and duplicate source IDs. Invalid snapshots do not partially update publication.

        | Kind | Payload |
        |---|---|
        | 1 sources | count u32 (1…32), then count × 40-byte source records |
        | 2 environment | thermal u32 (0 nominal, 1 fair, 2 serious, 3 critical), lowPower u32 (0/1) |
        | 3 sleep | empty; non-abortable will-sleep |
        | 4 wake | empty; completed power-on; host also refreshes sources/environment after wake |
        | 5 sleep-cancelled | empty; a vetoed idle-sleep attempt did not proceed |
        | 6 will-power-on | empty; early wake before most hardware is usable |
        | 0xffff ping | empty |
        | 0xfffe pong | empty, echoing ping sequence and timestamp |

        Each 40-byte source record:

        | Offset | Type | Meaning |
        |---|---|---|
        | 0 | u32 | snapshot-local source ID |
        | 4 | u32 | kind: 1 internal battery, 2 mains, 3 UPS |
        | 8 | u32 | percent 0…100, or 0xffffffff unknown |
        | 12 | u32 | flags: bit 0 present, 1 on external AC, 2 charging, 3 full; others zero |
        | 16 | u64 | time-to-empty ns, 0 unknown |
        | 24 | u64 | time-to-full ns, 0 unknown |
        | 32 | u32 | measured instantaneous power magnitude in milliwatts, 0 unmeasured |
        | 36 | u32 | reserved, must be zero |

        The frame/source codecs and page publication contain no Foundation and perform
        no steady-state heap allocation. IOPS/AppKit observation is regular Swift and
        may allocate. XPC dictionaries/shmem and health queue behavior are supplied by
        HostedDeviceWire; H7 owns authentication, listeners, and connection handoff.
        """#)

        DocText("Hosted platform registry").docHeading(1).tocID("hosted-platform-registry")

        DocMarkdown(#"""
        Register `try MacPowerDeviceProvider(driver: driver)` in `HostPlatform.devices`
        or `HostDeviceRegistry`. Kind is `power`; `open(slot: 0)` returns an owned HostPort
        send reference to the default driver's TWHD inbox; other slots throw. Retain the
        provider while ports are used. `HostedDriverEndpoint.send(frame:to:)` delivers
        host frames to `driver.receive`; replies use its injected HostedDeviceChannel.
        This is an alternative inbound transport, not a second concurrent writer to the
        same publication page. See mac-hid README for the inline Mach envelope.

        ```
        swift build && swift test
        ```

        Tests cover thermal mappings, power-draw measurement math and fixtures, source
        codec round trips and reserved-field rejection, real/no-battery IOPS samples,
        page publication,
        notifications→frames→page, root power registration and acknowledgement policy,
        power assertion acquisition, idempotence, failure ownership and release,
        sleep/wake service events, malformed/stale frames,
        ping/pong, and registry open/bad-slot plus Mach endpoint delivery. They do not
        physically sleep the machine or claim battery/thermal hardware endurance.
        `PowerScaleBenchmarkTests` repeats full 32-source snapshot publication,
        environment publication, duplicate-rejection walks, record codec round trips,
        power assertion transitions and root power-message handling over tens of
        thousands of frames, transitions or messages and rejects cost growth with
        history.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
