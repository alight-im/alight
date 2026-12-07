import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/mac-hid/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "mac-hid / HostedDeviceWire", path: "tarwin/drivers/mac-hid/operator-contract")
enum TarwinDriversMacHidOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Swift 6.2+, macOS 26+. Products: `HostedDeviceWire` (also shared by mac-audio
        and mac-power), `MacHIDCapture` (AppKit host), `MacHIDDriver` (virtual reports).
        Build and test with `swift build && swift test`.
        """#)

        DocText("Live input check").docHeading(1).tocID("live-input-check")

        DocMarkdown(#"""
        ```sh
        TARWIN_HID_LIVE=1 swift test
        swift test
        ```

        The opted-in test creates and activates a real NSWindow with a first-responder
        NSView. It posts tagged CGEvents at the HID event tap, pumps AppKit's event loop,
        and translates only the NSEvents delivered to that view. A test channel sends
        the resulting frames through `HostedDriverEndpoint.send` to slot 0 opened from
        a `HostDeviceRegistry` containing `MacHIDDeviceProvider`; there is no loopback
        shortcut into the driver. It checks 12 events and 20 ordered InputRing reports:
        Shift/A down/up (usage 4, modifier bit 2), relative mouse movement, click,
        button-held drag, line scroll, and continuous pixel scroll. Both scroll axes,
        the precise-scroll wire flag, absolute pointer companions, and continuous-clock
        timestamps are checked. Events are posted individually to prevent coalescing.

        Without the environment flag the live test returns without opening a window;
        the existing offline tests still run. Opted-in permission, focus, delivery, and
        Mach errors fail rather than skip. Run only in an unlocked graphical session:
        the test temporarily takes focus and moves the pointer. Explicit
        `activate(ignoringOtherApps: true)` was needed for the command-line xctest runner
        on this Mac; ordinary `activate()` did not focus the window.

        `CGPreflightPostEventAccess()` was already true on this Mac, and the live test
        posted successfully without new TCC grants or database writes. The system TCC
        database already had allowed Accessibility, PostEvent, and ListenEvent entries
        for `/Library/Devin/agent/devin-remote`. The runner was
        `/Applications/Xcode.app/Contents/Developer/usr/bin/xctest`. On another machine,
        grant Accessibility to the responsible terminal/test runner in System Settings
        → Privacy & Security → Accessibility, then relaunch it. Input Monitoring is not
        needed by this test: it receives events in its own view, not a global event tap.

        The live test also attempts magnify, rotate and swipe using **undocumented,
        test-only** CGEvent fields: type 29 (with type 30 as a delivery fallback), field
        110 for subtypes 8/5/16, field 113 for magnification, field 114 for rotation,
        field 115 for swipe direction, and field 132 for began/changed/ended phases
        (1/2/4). It checks delivered NSEvent types and the gesture reports' subtype,
        16.16 values, phases and timestamps through the same Mach path. No direct
        NSEvent construction substitutes for posting. These numeric fields are not
        supported public API and must not be copied into production event capture.
        The public SDK has no equivalent gesture constructor.

        Without field 132, magnify/rotate reached the app's event monitor but were not
        dispatched to the focused view on this Mac. Explicit phases enabled view
        delivery. The test posts a zero-valued begin, a nonzero change, and a zero-valued
        end. Fields 113 and 114 alias the same stored value on this Mac, so the test
        writes only the field for the active subtype. Missing gesture delivery fails with per-attempt
        NSEvent diagnostics instead of skipping or claiming success.
        """#)

        DocText("Hosted platform registry").docHeading(1).tocID("hosted-platform-registry")

        DocMarkdown(#"""
        Register `try MacHIDDeviceProvider(driver: driver)` in `HostPlatform.devices`
        (or a standalone `HostDeviceRegistry`). Its kind is `hid`; `open(slot: 0)` returns
        an independently owned `HostPort` send reference to the retained driver's frame
        inbox. All other slots throw. Keep the registry/provider alive while using ports.
        `HostedDriverEndpoint.send(frame:to:)` sends a TWHD frame to that inbox, which
        dispatches to `driver.receive` on a user-interactive serial queue. This is an
        alternative inbound transport: do not concurrently feed the same driver from
        XPC/loopback and Mach. Return traffic still uses its injected HostedDeviceChannel.

        Mach envelope (native host ABI): `mach_msg_header_t`, message ID `0x54574844`,
        then little-endian u32 TWHD byte length, frame bytes, zero padding to 4-byte size.
        No descriptors, reply right, or out-of-line data. Opened send rights are owned by
        HostPort and must not be independently deallocated. The receive right remains
        alive through Dispatch cancellation. Clock timestamps use
        `HostClock.monotonicNanos()` (continuous, includes sleep), not its absolute epoch.
        """#)

        DocText("Tessera.app integration").docHeading(1).tocID("tessera-app-integration")

        DocMarkdown(#"""
        H7 owns XPC service registration, listener acceptance, peer policy selection,
        and the AppKit event monitor. Construct `XPCDeviceChannel(serviceName:)`,
        `XPCDeviceChannel(endpoint:)`, or `XPCDeviceChannel(connection:)` only for a
        connection whose trust is established by the surrounding composition. A real
        cross-process listener must instead create the accepted connection first and
        wrap it with `XPCDeviceChannel(connection:requiring:)`; clients use
        `XPCDeviceChannel(serviceName:requiring:)` or
        `XPCDeviceChannel(endpoint:requiring:)`. Those failable wrappers install a
        `HostedXPCPeerRequirement` before activation and produce no channel when XPC
        refuses the requirement. Do not treat the connection as authenticated after
        that failure. The default service is `dev.tessera.tarwind.devices`; it is
        injectable. The channel takes over the connection's event handler and resumes it.
        Call `close()` when finished. Callbacks run on a user-interactive serial receive
        queue; configure them before traffic starts, and serialize sends from each
        producer. All buffers passed to callbacks are borrowed only for the duration of
        the call. Do not retain a `FrameView` or its payload beyond that call.

        `HostedXPCPeerRequirement` is the package's typed macOS peer-authentication
        boundary. `init(sameTeamSigningIdentifier:)` uses XPC's native same-team check;
        `init(platformSigningIdentifier:)` is for operating-system mediators only;
        `init(teamIdentifier:signingIdentifier:validationCategories:entitlements:)`
        builds an explicit lightweight code requirement. Its default validation
        categories match Apple's macOS team-identity peer requirement (development,
        TestFlight, App Store and Developer ID) and can be narrowed by the deployment.
        `init(lightweight:)` exposes typed signing identifier, team identifier,
        validation category, CD-hash, entitlement-query, system-volume, SIP-protection
        and init-process facts with `and`/`or`/`optional` composition. Repeated facts
        and operators use the LWCR array forms rather than being silently lost through
        XPC dictionary keys. Empty identifiers, empty collections, negative array
        indexes, empty hashes and NUL-containing strings are refused before reaching
        the kernel; no default entitlement is invented. H7 chooses the exact signing
        identifier, team and entitlement facts as trusted deployment policy. XPC checks
        the requirement on received messages and replies with
        `XPC_ERROR_PEER_CODE_SIGNING_REQUIREMENT` when a reply is expected; the channel
        classifies that and the other exported connection errors through
        `onConnectionEvent` so the host can tear down and reauthenticate rather than
        mistaking authentication loss for a malformed frame.

        XPC messages are dictionaries: `tw.frame` is XPC data containing exactly one
        frame. `tw.shmem` is an XPC shared-memory object, sent via `sendSharedMemory` and
        delivered via `onSharedMemory`; the receiving family negotiates the region layout
        and lifetime. `tw.object` is a whole nested XPC dictionary, sent via
        `send(object:)` and delivered via `onObject`; family envelopes use it when their
        metadata must stay attached to a nested shmem object. Because XPC preserves
        message order on a connection, a receiver that handles `onObject` synchronously
        has applied that publication before it handles later frames. No pointer values
        are transmitted. XPC ping handling is independent of UI event processing and
        answers on the high-QoS receive queue in every family. No agent or service
        listener is installed by this package.

        On the main actor create `HIDEventTranslator(channel:)`; call `setFocused(true)`
        only for the focused guest view. Forward its NSEvents using `translate`, providing
        the coordinate extent the guest treats as its window. When the event position has
        already been converted into that same coordinate system (for example a scanout
        view below the window origin), pass it as `location`; otherwise the event's
        `locationInWindow` is used. Call `setFocused(false)` on resign-key,
        view removal, or disconnect *before* closing the channel. It emits all-released
        keyboard, pointer, tablet, and consumer-control reports and clears local held
        state. Translation
        while unfocused is ignored. The translator does not consume or install a global
        event monitor. Forward received LED frames to `translator.receive` on the main
        actor (copy the borrowed frame before a queue hop). `MacKeyboardLEDController`
        is the matching physical-keyboard output side: construct/retain it on the main
        actor and call `apply` from `translator.onLEDs`. It tracks every HID keyboard
        (usage page 1, usage 6), including later hotplug, and writes the complete
        five-bit boot-keyboard bitmap to each writable Num/Caps/Scroll/Compose/Kana
        LED output or feature element. Bits 5...7 remain reserved and are ignored.
        New keyboards receive the current state when discovered; devices without LED
        elements are ordinary, while refused writes are counted in
        `writeFailureCount` and retried on the next state or rediscovery. There is no
        global macOS LED object, so each physical keyboard is written individually.

        On the driver side retain `MacHIDDriver(channel:ring:)`. It installs the receive
        callback. One receive producer and one input-service consumer own the SPSC ring.
        Descriptors correspond to device IDs 1 keyboard, 2 relative pointer, 3 tablet,
        4 gestures, 6 consumer control, and 7 indirect multitouch; no report IDs are
        prepended. Deliver LED output via `setLEDs`.
        """#)

        DocText("Frame wire format, version 1").docHeading(1).tocID("frame-wire-format-version-1")

        DocMarkdown(#"""
        All integers are little endian, unaligned. No native Swift struct layout is used.

        | Offset | Type | Meaning |
        |---|---|---|
        | 0 | u32 | magic bytes `54 57 48 44` (`TWHD`) |
        | 4 | u16 | version, 1 |
        | 6 | u16 | family: 1 HID, 2 audio, 3 power |
        | 8 | u16 | family-specific kind |
        | 10 | u16 | flags (zero unless specified below) |
        | 12 | u32 | payload length, at most 65,536 |
        | 16 | u64 | sender sequence (wrapping counter) |
        | 24 | u64 | host `mach_continuous_time` converted to nanoseconds |
        | 32 | bytes | payload, exactly the declared length |

        The decoder rejects truncated or trailing bytes, invalid magic/version, and
        oversized lengths without trapping. Unknown families/kinds can be decoded for
        forward compatibility but the HID driver ignores them. Sequence is diagnostic,
        not an acknowledgement or a replay filter. Timestamp is carried into each report.
        Every family reserves kind `0xffff` for ping and `0xfffe` for pong, empty payload;
        pong echoes the ping's sequence and timestamp. The host should ping input every
        500 ms and apply the DeviceKit restart budget externally.
        """#)

        DocText("HID kinds").docHeading(2).tocID("hid-kinds")

        DocMarkdown(#"""
        | Kind | Payload |
        |---|---|
        | 1 keyboard | 8 bytes: modifier bitmap, reserved zero, six page-7 usages |
        | 2 pointer | 17 bytes: buttons u8, dx i16, dy i16, vertical wheel i32 (16.16), AC Pan i32 (16.16), normalized window X u16, Y u16 |
        | 3 tablet | 13 bytes: flags u8, X u16, Y u16, pressure u16, tilt X i16, tilt Y i16, twist u16 |
        | 4 gesture | 17 bytes: type u8, delta X i32, delta Y i32, phase u32, momentum phase u32 |
        | 5 LEDs | 1 byte: standard boot-keyboard LED bitmap (Num/Caps/Scroll/Compose/Kana bits 0–4) |
        | 6 consumer | 2 bytes: little-endian bitmap of the 15 consumer controls below; bit 15 zero |
        | 7 touch | 53 bytes: ten fixed five-byte contact slots, scan time u16, present-contact count u8 |

        Keyboard modifier bits 0–7 mean left Control/Shift/Alt/GUI, right
        Control/Shift/Alt/GUI (usages E0–E7). Six-key overflow emits ErrorRollOver (1)
        in all slots. Each caps-lock flagsChanged emits a press/release of usage 0x39.
        Unsupported virtual
        keycodes are ignored. Repeated keyDown does not duplicate a held usage.

        Pointer button bits are NSEvent button numbers 0–4; coordinates clamp to
        0…65535, in the supplied window coordinate system (no Y inversion). Relative
        values clamp to signed 16-bit. Wheel flag bit 0 distinguishes precise pixel
        scroll from line scroll; fractional values survive transport. The driver
        accumulates sub-unit remainders and converts wheel/pan to signed 16-bit integer
        HID units (resetting remainders on unit changes). Each pointer frame produces a
        9-byte relative report and a 13-byte absolute tablet report with in-range set,
        zero pressure/tilt, and the normalized window coordinates.

        macOS 26 mouse cancellation means the missing mouse-up transitions will never
        arrive. The wire has no cancellation subtype: the translator clears every
        pressed host button and emits one zero-delta pointer frame at the cancellation
        position. A cancellation with no pressed buttons has no guest-visible transition
        and emits nothing.

        Tablet flags bit 0 is tip, bit 1 in-range, bit 2 the lower barrel switch
        (Button 1), bit 3 the upper barrel switch (Button 2), bit 4 inverted and
        bit 5 eraser; bits 6–7 are zero. macOS identifies the eraser end only in
        proximity events, so the translator preserves that inversion for subsequent
        points from the same proximity stream and reports inverted and eraser together.
        Pressure is 0…65535, tilt in signed degrees, twist 0…360 degrees. Forward
        tabletProximity as well as tabletPoint.
        Gesture types: 1 magnify, 2 rotate, 3 swipe, 4 smartMagnify, 5 force pressure.
        Deltas are signed
        16.16 (magnification factor delta, rotation degrees, or swipe X/Y respectively).
        SmartMagnify has no delta semantics. Phase fields contain NSEvent phase bits.
        System-defined subtype-8 special keys are consumer controls. `data1` carries
        the NX special key in its high half-word and the key state in the high byte of
        its low half-word; state `0x0a` is down. The report bitmap order is power,
        display brightness increment/decrement, keyboard illumination
        increment/decrement/toggle, mute, volume increment/decrement, play-or-pause,
        next/previous track, fast-forward, rewind and eject. Their HID Consumer-page
        usages are, in the same order, `0x30`, `0x6f`, `0x70`, `0x79`, `0x7a`,
        `0x35`, `0xe2`, `0xe9`, `0xea`, `0xcd`, `0xb5`, `0xb6`, `0xb3`, `0xb4` and
        `0xb8`; the report descriptor exposes those one-bit usages in that order.
        Repeated events that do not change a control's pressed state emit no report.
        Type 5 reinterprets the fields for Force Touch trackpad pressure gestures:
        delta X is the pressure magnitude in signed 16.16 (1.0 at a full stage-1 press),
        delta Y is the fractional stage transition in signed 16.16 (positive while
        approaching the next stage, negative while releasing the current one), the phase
        field carries the integer stage instead of phase bits, and momentum is zero.
        macOS exposes no constructor or event-tap posting path for pressure events, so
        this type has no offline or posted-event evidence: it is delivered only by real
        Force Touch hardware to the first responder, through the same 17-byte gesture
        encoding path the other subtypes use.

        Touch kind 7 is the indirect trackpad contact stream delivered to the focused
        scanout view's `touchesBegan/Moved/Ended/Cancelled` responder methods. It is a
        separate input device from pointer emulation. Each of the ten fixed slots uses
        five bytes: byte 0 bit 0 is HID Confidence, bit 1 is Tip Switch and bits 2...7
        are the contact identifier (1...10 while a touch owns the slot), followed by X
        and Y u16 in the touch surface's normalized 0…65535 coordinate space. This is
        the same flag order as Tarwin's native precision-touchpad translators. macOS
        measures indirect Y upward from the lower-left surface origin; the translator
        inverts it into Tarwin's digitizer top-down Y direction. Bytes 50...51 are the
        wrapping scan time in the descriptor's 100 µs units and byte 52 is the number
        of present contacts. Inactive slots are zero except that an end or cancellation
        first emits one tip-up snapshot in its old slot, regardless of whether the
        contact had been resting. Resting is not lifetime removal or tip removal: a
        thumb resting on the trackpad keeps its identity, contact ID and Tip Switch
        with Confidence clear, so a later active transition keeps the same slot. At
        most ten contacts are admitted; excess simultaneous contacts are ignored rather
        than overwriting live slots. `NSTouch.identity` values are compared with
        `isEqual` as AppKit requires, never by object address. Focus loss clears every
        slot and emits one empty snapshot. The public HID descriptor is a Touch Pad
        application collection whose report layout exactly matches these 53 bytes; X/Y
        are unitless because macOS exposes normalized indirect positions, not a trusted
        physical trackpad extent. Per-contact pressure and contact size are not
        invented because public AppKit does not supply them. Click, scroll and gesture
        semantics remain on the existing pointer and gesture devices. `NSTouch` has no
        public initializer and indirect touch events have no public event-tap posting
        path, so offline evidence exercises the same identity/phase contract through
        translator snapshots and scanout responder forwarding separately; only real
        trackpad hardware can produce AppKit's object-level end-to-end event stream.

        Reports and payloads have the same layout except the pointer conversion above.
        Driver rejects incorrect payload sizes and ignores unknown kinds.
        `InputReportRecord` holds deviceId, reportLength, timestampNs and 64 inline bytes;
        it is an in-process value, **not** a shared-memory ABI. Ring capacity must be a
        positive power of two. Slots allocate once at initialization. Acquire/release
        indices publish complete records; full rings drop new records and increment
        `overruns`. The consumer should reset input state if it observes a gap/overrun.
        The frame codec, report builder and ring use no Foundation or steady-state heap
        allocation; AppKit/XPC adapters are regular Swift and may allocate.
        `HIDScaleBenchmarkTests` proves the ring push/pop round trip, overflow drops,
        pointer, keyboard, tablet, gesture, consumer-control and maximum-size touch
        translation, end-to-end ten-contact touch tracking, and malformed-frame
        rejection each cost the same after hundreds of thousands of
        operations: no scan, allocation or compaction may appear with input history.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
