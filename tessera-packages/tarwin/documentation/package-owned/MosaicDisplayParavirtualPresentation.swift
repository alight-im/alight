import DocKit

/// Package-owned device-interface contract converted from `tessera-packages/tarwin/tarwin-gpu/MosaicDisplay.md`.
///
/// The conversion preserves the source prose, tables, links, decision records and command blocks as DocKit
/// markdown nodes, represents lower-level headings as typed DocKit headings and represents
/// the first markdown heading by the page title. No source statement is intentionally
/// summarised or dropped. The markdown original remains in the tree pending the
/// coordinated markdown-retirement migration; do not delete it in a conversion request.
@DocPage(title: "MosaicDisplay 1 — paravirtual presentation on Tarwin", path: "tarwin/gpu/mosaic-display-paravirtual-presentation")
enum MosaicDisplayParavirtualPresentation {
    static let content: [DocNode] = DocContentBuilder.build {
        DocMarkdown(#"""
        MosaicDisplay is the user-space compositor. It alone configures displays and
        the seat's input routing. Tarwin §22 supplies memory attribution, revocable
        doorbells, timeline fences and work intervals. DeviceKit supplies an isolated
        driver slot. KMetal is the graphics API and its `MTL4Driver` protocols are the GPU driver contract (Tarwin.md section 22); the host's Metal is only a hosted rendering backend, not the device contract. The rules above this document's limited paravirtual presentation profile are stated by Tarwin.md section 22.
        """#)

        DocText("Objects and ownership").docHeading(1).tocID("objects-and-ownership")

        DocMarkdown(#"""
        A display output is a compositor-owned mode and a pool of private backbuffers.
        Output configuration, z-order, focus, rotation and mode selection are not app
        GPU commands. A mode change, hot unplug or compositor restart retires the old
        output generation and its input map. Acquire only an unscanned backbuffer and
        never overwrite one still used for scanout. Drivers without hardware support
        for the required isolation must refuse the operation.

        Mosaic grants one client in one authenticated GPU context access to a surface.
        The grant binds the process, authenticated GPU context, compositor, nonzero
        context-local surface ID, non-repeating slot epoch, format and dimensions. IDs on the wire are local, not capabilities
        or addresses. Charge system or device-local backing and aliases once against
        the client job **before** admission; retain and drain mappings before refund.
        A destination must be writable and a blit source must be a separately retained
        readable image in that context, with disjoint backing, exact size and format.
        Do not infer authority from a guessed ID, the numerical process ID in an
        untrusted command, or a visible window. All grant resolution occurs under
        the kernel/driver registry's lifetime rules.

        A VM scanout, or each individual guest window (including Android), has a
        separate surface. The compositor can place these alongside native windows; it
        does not grant the VM a physical connector, a global input stream, or another
        app's pixels. TVMM owns guest-agent mapping and injection. Input is routed
        only with a live input grant, to the topmost hit surface in the **latched**
        layout in its local pixel coordinates. Revoking a surface/output or changing
        focus invalidates pending routing; keyboard input additionally requires the
        seat's current focus grant. Clipboard, camera, audio and file-picker grants
        are independent and not encoded by this interface.
        """#)

        DocText("Surface profile 1").docHeading(1).tocID("surface-profile-1")

        DocMarkdown(#"""
        This first profile is a real, limited presentation contract, not a complete
        KMetal API or any host GPU firmware ABI. Negotiate at context setup; no silent
        fallback. It uses single-sample linear BGRA8 2D images, no scaling,
        1…16384 pixels on each axis, and a single outstanding frame per surface.
        A clear fills the destination with one pixel value; a blit copies
        the complete 2D image. A hosted Metal provider implements those semantics
        with a render pass or blit encoder. The portable software provider implements
        them as exact memory fills and copies so every architecture has a reference
        backend; neither provider makes queueing itself a completion. Shader delivery stays on the separate
        verified module path. Unsupported formats, shader features and opcodes fail,
        rather than executing user code or bypassing the TVISA verifier. A guest
        binding needs no Apple SDK. A hosted provider may use the Metal SDK.

        Submit only on a prebound queue, with monotonic nonzero 64-bit serials (gaps
        allowed, never wrap). The trusted presentation WorkInterval supplies a
        monotonic deadline and aligns scheduler donation to the driver's workers.
        Reject new work for a retired epoch. Queueing or dispatch does **not** signal
        the exported Fence; signal only the frame actually completed by the device.
        The scheduler and coherent fence word remain Tarwin kernel services.
        """#)

        DocText("Command (64 bytes, little-endian)").docHeading(2).tocID("command-64-bytes-little-endian")

        DocMarkdown(#"""
        | Offset | Width | Field |
        |---:|---:|---|
        |0|4|ASCII TMS1|
        |4, 6|2 each|version 1; opcode 1 clear+present or 2 blit+present|
        |8, 16, 24|8 each|slot epoch, serial, surface|
        |32|8|local source image for blit; zero for clear|
        |40|8|nonzero work-interval deadline|
        |48|4|linear BGRA8 (B in low byte), zero for blit|
        |52, 56|4 each|exact grant width and height|
        |60|4|reserved zero|
        """#)

        DocText("Completion record (32 bytes, little-endian)").docHeading(2).tocID("completion-record-32-bytes-little-endian")

        DocMarkdown(#"""
        ASCII TMC1 at 0; u16 version=1 at 4; u16 phase at 6; u64 epoch, serial and
        surface at 8, 16 and 24. No unbound mailbox may supply a completion. On the
        user-mode queue transport this record occupies the first 32 bytes of a
        64-byte fixed slot; bytes 32…63 of that slot are reserved zero and are
        validated before the record is interpreted.

        1. Phase 1 (rendered): exact successful GPU completion; ownership passes to
           the compositor, not back to the producer.
        2. Phase 2 (released): compositor no longer samples the source; only after
           phase 1, and only once. A copy into private scanout storage releases its
           inputs **after** the copy GPU completes; it does not mean scanout latched.
        3. Phase 3 (failed): fail the submission and quarantine retained mappings.
           A provably unsubmitted command can return without an outstanding frame;
           an indeterminate submission is never retried in place. On failure, unplug
           or restart discard outstanding tickets, notify waiters of loss and drain
           GPU, CPU and scanout access before releasing storage. Rebind with a fresh
           epoch. A stale, reordered or duplicate reply never frees another frame.
        """#)

        DocText("Transport profile 1").docHeading(1).tocID("transport-profile-1")

        DocMarkdown(#"""
        Commands and completions use two separate single-producer/single-consumer
        shared-memory rings. The command ring's only producer is the guest endpoint
        and its only consumer is the device endpoint; the completion ring runs in the
        opposite direction. The binding that creates each shared-memory object
        initializes it exactly once before publishing it and owns its lifetime and
        cache-coherence policy. A ring is byte layout:

        | Offset | Content |
        |---:|---|
        |0|u64 monotonic producer position|
        |64|u64 monotonic consumer position|
        |128|`capacity` fixed slots|

        The capacity is a power of two from 64 through 65,536, as required by
        Tarwin.md section 22. Command slots are 64 bytes and completion slots are
        64 bytes (a 32-byte completion record plus 32 reserved-zero bytes). Positions
        never wrap; a slot index is
        its position modulo capacity. The producer copies the complete slot before a
        release store of the next producer position. The consumer acquires that
        position, copies the slot into private memory, validates only the copy, and
        then releases the next consumer position. Valid positions always satisfy
        `consumer <= producer` and `producer - consumer <= capacity`; a violation or
        position wrap is a transport violation. Quarantine the lane and drain it
        rather than treating shared bytes as queue evidence.

        Ring notification is outside these bytes. The guest may write a designated
        doorbell only after release publication of command positions; the device may
        raise the bound interrupt only after release publication of completion
        positions. The rings themselves perform no allocation, kernel call, doorbell
        or interrupt. A full command ring is definite non-submission, not ownership
        of a frame ticket. A full completion ring is backpressure, never completion
        loss: the device retains the exact receipt, publishes FIFO completions before
        newer completion evidence, and retries publication as the guest consumes
        slots. Internal retention does not signal the client or make the frame
        compositor-ready before the ring publication exists.
        """#)

        DocText("Doorbell page").docHeading(2).tocID("doorbell-page")

        DocMarkdown(#"""
        Each negotiated queue pair has one doorbell page, of the guest's page size,
        in the device's memory aperture. The page is never backed by memory: the
        hosting machine delivers every access to the device model, which handles it
        as follows.

        |Access|Result|
        |---|---|
        |32-bit store at offset 0|The queue's notification edge. The stored value is not interpreted.|
        |Any other store|Fault to the accessing processor; the lane is quarantined and the page closes.|
        |Any load or instruction fetch|Fault to the accessing processor. No data is returned and no device state changes.|
        |Any access after the page is stopped or closed|Fault.|

        Edges coalesce: the ring positions say how much work there is, an edge only
        says to look. Stopping the page is the first step of queue teardown and the
        device half of revoking the grant; an edge not yet consumed is discarded.

        A device that implements this advertises the `trappedDoorbell` capability
        bit, which profile 1 requires. It is what makes the guest's mapping of the
        page write-only: no supported instruction set has a store-only user leaf the
        kernel controls, so a Tarwin guest grants a doorbell page only when the
        device's enumerated contract says loads and fetches fault beneath it (Tarwin
        section 22.3, Tarwin.md section 22; decisions GP-044 and GP-045). The guest's
        own leaf for the page is still uncached and never executable.
        """#)

        DocText("Device interface 1").docHeading(1).tocID("device-interface-1")

        DocMarkdown(#"""
        The wire contract above says what a negotiated lane does; this section is
        how a guest finds the device and negotiates one. `tessera.tvgpu` is a
        memory-mapped platform device, never virtio and never a PCI function: the
        hosting machine describes it in the guest's firmware device inventory (the
        DTSpec tree a Tarwin guest boots with) as one contiguous uncached MMIO
        region plus one interrupt per lane. The region is byte layout:

        |Range|Content|
        |---|---|
        |page 0|The control page below|
        |lane *i*'s 64 KiB slot, from byte `65536 * (i + 1)`|That lane's doorbell page at the slot's base; the rest of the slot is not present|

        The 64 KiB stride holds any guest page size up to 64 KiB, so every lane's
        doorbell sits at a fixed offset whatever the guest's page size is. The
        region's total byte count follows from the lane count the control page
        advertises. Every access width is exact and naturally aligned: a narrow,
        wide, misaligned or out-of-range access faults to the accessing processor
        and changes nothing, except that a doorbell-page access follows the
        doorbell rules above. Loads and stores to unlisted offsets of the control
        page fault. All values are little-endian. The device model mediates every
        access; none of these bytes are backed by memory the guest can read or
        write underneath it.
        """#)

        DocText("Control page").docHeading(2).tocID("control-page")

        DocMarkdown(#"""
        Read-only identity, all valid from the first access:

        |Offset|Width|Field|
        |---:|---:|---|
        |0|4|ASCII `TVG1` (bytes 54 56 47 31)|
        |4|4|interface version 1|
        |8|8|feature bits, the same bits profile negotiation uses; the baseline bits `mosaicDisplay1`, `userModeQueue` and `trappedDoorbell` are always set|
        |16|4|maximum command-ring capacity|
        |20|4|maximum receipt-ring capacity|
        |24|4|lane count, 1…64|
        |28|4|reserved zero|
        |32|8|device epoch: nonzero while the device is live, advancing on device reset or power loss. A lane epoch never survives it|

        Per-lane negotiation, addressed through the lane selector:

        |Offset|Width|Field|
        |---:|---:|---|
        |64|4|`LANE_SELECT`, read/write: the lane the registers at 72…192 address. Values outside the lane count fault the store|
        |68|4|`LANE_STATUS`, read-only: 0 idle, 1 live, 2 quarantined|
        |72|8|`LANE_EPOCH`, read-only: nonzero exactly while the lane is live; a fresh negotiation never repeats it|
        |80|8|`REQ_FEATURES`: the complete optional feature set the client will use|
        |88|4|`REQ_COMMAND_CAPACITY`
        |92|4|`REQ_RECEIPT_CAPACITY`
        |96|8|`REQ_CLIENT`: the nonzero guest-chosen client identity of the lane|
        |104|8|`REQ_CONTEXT`: the nonzero guest-chosen context identity|
        |112|8|`COMMAND_RING_BASE`: guest-physical base of the command ring's bytes|
        |120|8|`RECEIPT_RING_BASE`: guest-physical base of the receipt ring's bytes|
        |128|4|`NEGOTIATE`, write-only: a store of 1 evaluates the request atomically|
        |132|4|`NEGOTIATE_RESULT`, read-only: 0 unevaluated, 1 accepted, 2 refused|
        |136|4|`LANE_RESET`, write-only: a store of 1 tears the lane down|
        |140|4|reserved zero|

        The negotiation registers are writable only while the lane is idle; a store
        to one of them on a live or quarantined lane faults and changes nothing.
        The evaluation is the negotiation of transport profile 1 done atomically:
        version 1 exactly, requested bits present in the device's features, unknown
        bits refused, capacities inside the advertised maxima, nonzero identities,
        each ring base aligned to 128 and holding exactly the ring byte count of
        its capacity, the two rings disjoint, neither ring overlapping another
        lane's ring or registered backing, and every ring byte inside memory the
        machine gives the device. The overlap refusal is evaluated before any ring
        byte is written. Failure of any rule is refusal, never a weaker
        lane; refusal leaves the lane idle and the request registers untouched, and
        a refused client may rewrite them and evaluate again. Acceptance zeroes the
        ring bytes before the lane is published, makes the lane live with a fresh
        nonzero epoch bound to the current device epoch, and binds the doorbell
        page of the lane's slot to it. Ring memory stays the client's: the device
        reads command slots and writes receipt slots there, and the client
        reclaims it only after teardown completes.

        `LANE_RESET` is terminal teardown: the doorbell page closes first, every
        further access to it faults, a valid command already published but not yet
        consumed and an outstanding uncompleted frame each receive exact failure
        ownership, and the lane returns to idle only after GPU and scanout access
        has drained. A lane that misuses its doorbell or corrupts its rings is
        quarantined rather than reset; a quarantined lane never accepts a new
        negotiation under its old epoch, and `LANE_RESET` is what returns it to
        idle.

        Per-lane image registration, under the same selector:

        |Offset|Width|Field|
        |---:|---:|---|
        |144|8|`REG_ID`: the nonzero context-local image or surface identity|
        |152|8|`REG_BASE`: guest-physical base of the backing, page-aligned|
        |160|8|`REG_BYTES`: backing byte count|
        |168|4|`REG_WIDTH`
        |172|4|`REG_HEIGHT`
        |176|4|`REG_SUBMIT`, write-only: a store of 1 registers an image, a store of 2 retires, a store of 3 registers the lane's surface|
        |180|4|`REG_RESULT`, read-only: 0 unevaluated, 1 accepted, 2 refused|

        Registration is how wire commands that name a surface or a blit source
        resolve: the command's 64-bit identity is valid only against a live
        registration of the lane's own context. The registration registers are
        writable only while the lane is live, since the registration binds the
        lane's context; a store to one of them on an idle, quarantined or
        tearing-down lane faults and changes nothing. A registration is exact: linear
        BGRA8, width and height in 1…16384, `width * height * 4` within the byte
        count, and the whole backing inside memory the machine gives the device.
        Duplicate live identities, another lane's memory, unaligned bases and
        short backing refuse. Backing also refuses when it overlaps any live lane's
        ring memory or another lane's registered backing. Aliases inside the owning
        lane may register, are charged once, and still cannot serve as overlapping
        source and destination of one blit. One lane presents exactly one surface:
        a store of 3
        registers the image as the lane's presentation surface, a second live
        surface registration on the lane refuses, and a surface is also a
        registered image for blit-source resolution. A lane whose negotiation has
        no surface registered before its first command fails that command's
        submission as inadmissible rather than presenting to a guessed target.
        Retirement refuses while a frame sampling or
        presenting the image is outstanding; after it the identity resolves
        nothing, and re-registration is a new registration, never a continuation
        of the old one. A lane teardown or device epoch change retires every
        registration of the lane after the same drain.
        """#)

        DocText("Interrupts").docHeading(2).tocID("interrupts")

        DocMarkdown(#"""
        Lane *i*'s completion interrupt is the *i*-th interrupt of the device's
        firmware description. The device raises it only after release-publishing a
        receipt-ring position for that lane, never for command consumption,
        negotiation or a doorbell edge, and never when the position did not
        advance. Edges of it coalesce exactly as doorbell edges do: the ring
        positions, not the interrupt count, say how much there is.



        The opaque baseline clears the private target to black and copies each ready
        surface back-to-front, clipping in widened signed coordinates at output
        boundaries. Admit the whole frame before submitting work. Do not render a
        duplicate surface in one transaction, sample an unready surface or release a
        sampled source early. Hit testing uses the same placements in reverse order.
        The baseline omits blending, HDR, transforms, cursor planes and overlays;
        do not advertise them. Future profiles require negotiated versions.

        Test command bytes and zero-padded completion slots independently across
        guest and TVMM, read back actual Metal-rendered pixels, verify source grants,
        stale completions and separate render/release, and compare composed pixels
        with input geometry. The portable software provider must additionally execute
        those bytes through the ring transport into readable pixels and through a
        completed compositor copy before release.
        A hosted device (even with real MTLCommandBuffer completion) is not booted
        Tarwin, a physical display driver, a working interrupt-driven native Fence,
        display mode setting, an authenticated seat router or a deadline measurement.
        """#)

        // tarwin-operator-conversion-source-end
    }
}
