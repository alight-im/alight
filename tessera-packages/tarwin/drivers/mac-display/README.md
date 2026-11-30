# macOS MosaicDisplay output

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
copy is still running. The view reports presentation only after both the window
blit has completed on the GPU and the matching drawable callback carries a
finite, positive `presentedTime`, in either callback order. The driver copy
and the window blit alone are not presentation. Host transport (including
XPC authorization and IOSurface transfer) is provided by Tessera.app.

## Physical screen lifecycle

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

Run `swift test` on macOS 26 or later in a logged-in window session with a
Metal device, or `swift run mac-display-demo` for the standalone Mosaic
sample. The demo uses local quota and fence adapters; it does not run Tarwin.
