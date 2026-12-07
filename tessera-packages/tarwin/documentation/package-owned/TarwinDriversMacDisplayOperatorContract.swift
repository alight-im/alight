import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/mac-display/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "macOS MosaicDisplay output", path: "tarwin/drivers/mac-display/operator-contract")
enum TarwinDriversMacDisplayOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        Create a `MacDisplayOutput` for each output ID with the selected Metal device
        and a retained implementation of `MacDisplayTransport`. Attach its `makeView()`
        to the Tessera.app window. The view starts its display link and reports
        pixel dimensions, backing scale, refresh rate, and generation changes. Call
        `stop()` when closing the output. An app hosting the `CAMetalLayer` itself
        instead supplies the mode and calls `start()` and `stop()`.

        The app forwards mode and display-link timing to the driver. On receiving a
        driver-owned composition frame it calls `receive` with the imported IOSurface
        and frame identity. Scanout is registered as a command-buffer completion
        handler before that same blit command buffer commits, never through an
        independent immediate `MTLDrawable.present` or Metal's schedule-time
        convenience presentation, either of which could expose the target while its
        copy is still running. The completion edge also revalidates the frame's mode
        generation before invoking the drawable: Metal cannot cancel a committed copy,
        but a frame invalidated by resize, removal or output shutdown never reaches
        scanout. The view reports presentation only after both the window blit has
        completed on the GPU and the matching drawable callback carries a finite,
        positive `presentedTime`, in either callback order. The driver copy and the
        window blit alone are not presentation. Host transport (including XPC
        authorization and IOSurface transfer) is provided by Tessera.app.
        """#)

        DocText("Scanout input capture").docHeading(1).tocID("scanout-input-capture")

        DocMarkdown(#"""
        The view returned by `makeView()` accepts first responder and first mouse. When
        it enters a window it enables mouse-moved events there and claims first
        responder unless an embedded host control already owns it. The view forwards
        keyboard (including key equivalents), button, motion, wheel, gesture,
        Force Touch pressure, tablet, mouse-cancellation and indirect touch lifecycle
        events through `MacDisplayOutput.inputHandler`, with each location converted
        into the output view's own coordinate system and paired with that view's
        extent. The scanout view explicitly allows indirect touch types and requests
        resting touches, since AppKit otherwise defaults modern views away from this
        delivery. Raw `NSTouch` positions remain touch-surface-relative inside the HID
        translator rather than being reinterpreted as direct scanout positions. Focus is true
        only while the output view is first responder of a key window; stopping the
        output always resigns input focus. These are trusted host hooks, not client
        authority.

        `MacDisplayInputBridge(output:translator:)` is the owned binding to
        `MacHIDCapture.HIDEventTranslator`. It is exclusive for the output, must be
        retained while input is bound, and its `disconnect()` emits the translator's
        all-released reports before detaching. Tessera.app/H7 still owns event policy
        outside the scanout view, authentication and the XPC channel; the bridge only
        connects events the focused scanout view actually receives.
        """#)

        DocText("Trusted in-process GPU transport").docHeading(1).tocID("trusted-in-process-gpu-transport")

        DocMarkdown(#"""
        `MacDisplayGPUTransport` is the reusable binding between these outputs and a
        `HostedMetalGPU` instance. It is trusted host code: its nonzero compositor
        identity is injected once, never taken from a guest. `makeOutput(id:)` creates
        an output whose generation counter starts at the GPU's authoritative retained
        generation for that output identity. Reusing generation zero for a replacement
        object is a replay: `HostedMetalGPU` intentionally remembers a removed output's
        generation, so reattached objects must continue from it rather than restart.
        Custom output construction can pass the same value as `initialGeneration`;
        a transport implementing `MacDisplayOutputGenerationSource` lets the screen
        service seed it automatically.

        The transport configures and removes GPU outputs from host lifecycle callbacks,
        forwards timing through `timingHandler`, and reports whether each presentation
        acknowledgement was accepted through `presentationHandler`. After composition,
        `offerCompletedFrame(output:)` collects one finished copy and offers its frame
        to the registered live output object. If that object has vanished or refuses
        the frame, the transport immediately discards it at the GPU so backing storage,
        producer references and hit-map state drain rather than remaining retained.
        Producer and import receipts are still returned to the caller for completion
        on their authenticated lanes. This in-process transport does not replace H7's
        authenticated XPC/IOSurface transport across process boundaries.
        """#)

        DocText("Authenticated cross-process scanout transport").docHeading(1).tocID("authenticated-cross-process-scanout-transport")

        DocMarkdown(#"""
        `MacDisplayXPCPeer` carries the scanout boundary over one already accepted and
        authenticated XPC connection. H7/Tessera.app still owns service registration,
        peer policy selection, connection handoff and restart policy. For a real
        cross-process connection construct the peer with
        `MacDisplayXPCPeer(connection:requiring:)` and a `HostedXPCPeerRequirement`
        from `mac-hid`'s shared HostedDeviceWire; installation happens before the peer
        starts the connection and failure produces no peer. The unauthenticated
        connection initializer is only for a connection whose trust the surrounding
        composition has already established. Supply the connection before activating
        it, construct the scanout or driver binding, and let that binding start it.
        Malformed dictionaries are dropped before touching output or GPU state.

        `MacDisplayXPCScanoutTransport` is the output-side `MacDisplayTransport`: mode,
        removal, timing and presentation callbacks become XPC messages, while incoming
        frame messages are offered only to the registered live output with the same
        identity. A frame for a missing output or a distinct rejected generation is
        acknowledged as discarded so GPU backing drains. A duplicate frame identity is
        dropped without a second acknowledgement because it cannot be distinguished
        from the frame already using that backing.

        `MacDisplayXPCGPUTransport` is the driver-side binding to `HostedMetalGPU`.
        Incoming modes configure its output, removals invalidate them, timing is
        forwarded to its handler, and presentation acknowledgements call
        `finishPresentation`. `offerCompletedFrame(output:)` collects one finished GPU
        copy, serializes its IOSurface as an XPC surface object and transmits it with
        the exact output/generation/serial identity. If that frame cannot be encoded
        it is discarded locally. XPC errors are forwarded through the peer's connection
        error handler; the driver binding also discards exactly its unacknowledged
        offered frames at the GPU, since a lost connection can never supply their
        scanout acknowledgements. When the GPU refuses a mode as stale or replayed, the
        driver returns a generation-seed message; the scanout binding advances the live
        or next replacement output beyond that seed and republishes the unchanged
        physical mode, so generation recovery does not depend on positional screen
        identity or process restart ordering.

        Messages are dictionaries with version `tw.display.version` = 1 and kind
        `tw.display.kind`. Integer fields are XPC uint64 values. Frame kind 1 carries
        `output`, `generation`, `serial` and `surface`; the surface must be nonplanar
        BGRA8 with four-byte elements and bounded scanout geometry. Presentation kind
        2 carries the same identity plus `result` (1 presented, 2 discarded) and, for
        presented, positive finite `time`. Mode kind 3 carries output, generation,
        width, height, scale and refresh. Removal kind 4 carries output and generation.
        Timing kind 5 carries output, generation, nonzero deadline and target, with
        target never before deadline. Generation-seed kind 6 carries output and seed.

        | Key | Meaning |
        |---|---|
        | `tw.display.version` | wire version, exactly 1 |
        | `tw.display.kind` | message kind above |
        | `tw.display.output` | nonzero output identity |
        | `tw.display.generation` | nonzero mode generation for frame-bearing kinds |
        | `tw.display.serial` | nonzero frame serial |
        | `tw.display.surface` | IOSurface XPC object |
        | `tw.display.result` | 1 presented, 2 discarded |
        | `tw.display.time` | positive finite presented time |
        | `tw.display.width` / `tw.display.height` | mode pixel extent |
        | `tw.display.scale` | positive finite backing scale |
        | `tw.display.refresh` | positive refresh rate in Hz |
        | `tw.display.deadline` / `tw.display.target` | nonzero host deadline and target presentation ticks |
        | `tw.display.seed` | driver-owned minimum initial generation |

        Unknown or malformed kinds, versions, values and surface objects are not valid
        messages.
        """#)

        DocText("Physical screen lifecycle").docHeading(1).tocID("physical-screen-lifecycle")

        DocMarkdown(#"""
        `MacDisplayScreenService` reconciles the host window server's `NSScreen`
        inventory with hosted outputs. A screen is admitted only through the nonzero
        display number in its device description, never through its positional index:
        removing the first display must not renumber the second. A screen without
        that identity, or a duplicate identity in one inventory, is rejected and
        counted in `rejectedScreenCount` rather than receiving an ambiguous output.
        Reconciliation keeps an unchanged identity's output object, retires an absent
        identity with `outputRemoved`, and gives a reattached identity a fresh output
        object and generation. Geometry, backing-scale and refresh changes reuse the
        same output object but publish a fresh mode generation.

        The service observes `NSApplication.didChangeScreenParametersNotification` after
        `start()`; `reconcileScreens()` can also be driven by a host display event
        source. `stop()` retires every output. Its default window is a borderless
        screen-covering keyable window at the screen-saver level because the hosted
        compositor owns the entire scanout. A host that needs different window policy
        injects a `MacDisplayWindowFactory`; the service still owns the screen frame,
        attaches the output view, keeps the window ordered front while its screen
        remains, and never reuses a window across hardware identities. Closing or
        ordering out that window is a window-policy violation, not physical output
        loss: reconciliation restores it without replacing the output generation. If
        the view or output generation has already died, reconciliation retires the
        remains before creating a fresh output. The transport object is weakly
        referenced, as with `MacDisplayOutput`, so the host must retain it.

        While at least one physical hosted output exists, `MacDisplayScreenService`
        holds the host's user-idle display sleep power assertion through the narrow
        `MacDisplayScanoutPowerAssertions` boundary. Pass the shared
        `MacPowerHost.assertions` controller when the host composition has one;
        otherwise the service owns a `MacPowerAssertionController` for this purpose.
        The display assertion also prevents user-idle system sleep but never blocks
        lid close, explicit user sleep, low-battery sleep or thermal sleep. It is
        acquired only after a real output exists, released after the last output is
        retired, and unchanged reconciliation never churns IOKit power state. Creation
        or release failure is reported through `lastScanoutPowerAssertionError` and
        `scanoutPowerAssertionFailureCount`; because mac-power transitions are
        all-or-nothing, the unchanged active state makes the next reconciliation or
        `stop()` retry the exact transition instead of dropping or duplicating an
        assertion.

        Run `swift test` on macOS 26 or later in a logged-in window session with a
        Metal device, or `swift run mac-display-demo` for the standalone Mosaic
        sample. The demo uses local quota and fence adapters; it does not run Tarwin.
        `DisplayScaleBenchmarkTests` measures the per-frame presentation lifecycle,
        generation-invalidation discard, XPC wire encode/decode and rejection, stale
        frame validation and unchanged-mode refresh across one hundred thousand
        iterations each and rejects any cost growth with frame history.
        `MacDisplayScreenServiceTests` covers physical-identity reconciliation and the
        scanout power assertion's exact acquire/release, no-churn and failure-retry
        lifecycle with an injected all-or-nothing power boundary.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
