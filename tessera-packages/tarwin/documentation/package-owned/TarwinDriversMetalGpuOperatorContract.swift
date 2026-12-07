import DocKit

/// Package-owned operator, validation and architecture contract converted from `tessera-packages/tarwin/drivers/metal-gpu/README.md`.
///
/// The conversion preserves the source prose, tables, links and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "Hosted Metal GPU", path: "tarwin/drivers/metal-gpu/operator-contract")
enum TarwinDriversMetalGpuOperatorContract {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        `HostedMetalGPU` is the macOS DeviceKit-side executor for the existing
        `TvGpuGuest` surface profile. Its caller supplies authenticated client,
        GPU-context and compositor identities, slot epochs, retained read grants, a
        scheduler deadline in host ticks, and the accounting and fence services.
        Surface keys are the complete client/context/surface triple; the same numeric
        surface in another authenticated context is distinct. Do not pass through
        identities or read grants supplied by the client. Admission takes the trusted
        execution timestamp from the driver's injected clock, `mach_absolute_time` by
        default, immediately before Metal encoding and commit. The caller's `now`
        must also be before the deadline, but it is not the execution clock. At or
        after the deadline the command is definite non-submission: no encoder or
        command buffer is created and the same bytes may be submitted again before
        the deadline.

        The driver charges the actual IOSurface allocation before returning a grant.
        The kernel implements `HostedGPUAccounting` with its job/footprint and process
        handle state, preserving the supplied `GpuAllocation` through retirement.
        Render polling is indexed by surfaces with accepted work. Read-source
        retention, compositor copy/hit retention and duplicate imported-backing
        rejection are reference-counted or indexed as they are acquired and completed;
        none of those frame paths scans the tables of idle surfaces, outputs or host
        imports. `HostedRenderFence` advances
        its Metal shared event after the command buffer
        completes successfully, then signals the Tarwin timeline via `HostedFenceSink`.
        The sink can use `HostedRenderFence.signal` with the bound Signal handle,
        `FenceObject`, and scheduler; on disconnect it must wake the kernel waiters
        with device loss. The raw Metal event is not a capability handed to clients.

        `pollRenders()` returns driver receipts. `collect(output:)` only returns
        compositor release receipts after GPU copy completion; a returned frame owns
        private output storage, not producer memory. Output generation state survives
        removal so a reattached output identity cannot replay stale frames;
        `requiredInitialGeneration(output:)` is the authoritative seed a replacement
        host output object must use before publishing its first new mode. Each output
        uses `MosaicMetalOutput` as its generation-owned pool of at most two private
        backings: one may be latched for scanout while the other is copied or offered.
        Guest compositions complete through the owner's exact `MosaicComposition`
        receipts; trusted host-import copies are bound as external copies with one
        terminal completion answer. A backing is reused only after the state that
        retained it drains: presentation discard, replacement by the next successful
        latch, or generation retirement. Queueing alone is never drain evidence. Send
        the frame over the trusted display transport with its output/generation/serial
        identity. Keep the last latched hit map until a valid presented
        acknowledgement arrives, or retire it on a mode change. The transport must
        discard or acknowledge each offered frame; on a lost connection it must
        drain host access before discarding it. Hit-test results still require the
        seat router to check live input grants.

        For a CPU-rendered preview or boot console, trusted host code can use
        `importSurface(_:client:context:compositor:epoch:surface:)` to retain a nonplanar BGRA8
        IOSurface without charging a Tarwin client or exposing a guest grant. Unlock
        CPU writes before calling `compose(output:generation:compositor:importedPlacements:)`.
        On successful admission, do not write the source again until its entry in
        `collect(output:).importedReceipts` arrives. A `.released` receipt permits reuse;
        a `.failed` receipt is terminal and the import must be retired. Use
        `retireSurface(_:)` to stop new copies, retrying after collection if one is
        outstanding. Retiring does not wait for presentation of the private output copy.
        An empty imported placement list is a valid opaque black frame, matching an
        empty guest composition. A live private output backing handed to the display
        transport is refused as an import source rather than allowing scanout backing
        to alias a later copy target. That registration follows exact logical backing
        lifetime: output-pool membership plus an undrained copy, presentation or latch.
        Generation retirement and composition drain unregister the one backing directly,
        so mode invalidation does not scan backing history. Imports share the output's
        generation and presentation rules, but do not expose guest hit targets or mix
        with guest placements in a single composition.

        Open the host service slots via `HostedGraphicsDeviceProvider.Kind` in the
        hosted kernel's `HostDeviceRegistry` (`gpu` and `display`). The binding can
        register `HostedGraphicsDeviceProvider` with an opener that verifies the slot
        and returns a fresh send-right reference to its service. The provider does
        not allocate an unserved placeholder port.

        Run `swift test` here on macOS 26 or later. The hosted tests do not imply a
        booted Tarwin system, physical scanout evidence, or a latency result.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
