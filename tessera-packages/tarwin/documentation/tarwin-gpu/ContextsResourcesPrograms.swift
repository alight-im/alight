import DocKit

/// Conceptual documentation for Tarwin's GPU contexts, resource admission and
/// verified device programs (Tarwin.md sections 22.5, 22.6 and 22.7).
///
/// This page carries the concepts; the exact API contracts are inline on
/// `GpuContextRegistry`, `GpuResourceRegistry` and `GpuProgramRegistry`.
@DocPage(title: "GPU contexts, resources and programs", path: "tarwin/gpu/contexts-objects")
enum GpuContextsResourcesProgramsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Everything a GPU does for a client happens inside a context, names resources the kernel admitted, and executes only programs the verified-module path froze. These three registries are the boundary where client-supplied identifiers stop being trusted: a context proof is identity for one composition step, a resource ticket is exact shape and usage evidence, and a program is a digest of bytes a verifier accepted. None of them is continuing authority.
        """#)

        DocText("Contexts bind epoch and entitlement").docHeading(1).tocID("contexts")

        DocText(#"""
        A context binds one client process, one adapter, one device epoch and the client's effective entitlement set (section 22.6 rule 2). Render, compute, video decode, video encode, protected operations, low-latency presentation and performance access are independent authority bits drawn from the process's current signed-executable and job-ceiling intersection — the seven exact KMetal entitlement spellings of section 25.4. Creation fails when the process lacks the entitlement for the requested operation class, when the adapter does not support a required feature, or when the DeviceKit slot is being replaced. Adapter capabilities are exact and immutable for a device epoch: a driver reports the lack of a feature rather than emulating it with weaker isolation, coherence, precision or memory lifetime.
        """#)

        DocText(#"""
        The registry issues direct-index generation tickets over fixed slots, and a proof must be resolved for every single use against the current device epoch, the live process and the current executable/job entitlement intersection. This is the load-bearing rule of the whole subsystem: a copied proof is identity and epoch evidence, never continuing authority after a job ceiling tightens. Reset, driver restart, process death and device removal invalidate the epoch, and a stale command, completion or mapping must not affect a replacement context — old-epoch proofs simply fail composition rather than being reinterpreted. Exact removal requires positive drain evidence, so a slot generation cannot be reused while anything still names it.
        """#)

        DocText(#"""
        Drain evidence itself is scoped evidence. Removal and retirement operations first resolve the ticket to the exact live generation and lifecycle state that can retire; only then do they poll the driver or platform callback. A malformed ticket, a stale generation, an import/export ticket of the wrong kind, a still executing batch or an execution whose command-buffer lease has not ended never consumes or perturbs drain state. That ordering matters because positive drain evidence is often one-way device or memory-owner state: it must belong to one exact object lifetime rather than being spendable by an invalid request.
        """#)

        DocText(#"""
        The driver has the same boundary on its own side. `KMetalAdapterEpoch` freezes one adapter's exact capability facts for one device epoch, ends admission into that epoch, accounts for exactly one reset or loss indication per still-open enrolled context, and rebinds only after that count reaches zero; escalation from reset to loss is a fresh indication, not a silent edit of what a client was told. `KMetalContextTable` then creates generationed driver contexts only for the live epoch, required family features and the current kernel entitlement intersection. Every use resolves process, epoch, operation class and the fresh entitlement query again, and the proof handed to object tables is narrowed to the operations still entitled. Close is immediate for admission but drain-gated for slot reuse. This keeps the driver from treating a client-visible context object as continuing authority while still avoiding an epoch-end scan of unrelated contexts.
        """#)

        DocText("Resources carry explicit usage").docHeading(1).tocID("resources")

        DocText(#"""
        Buffers are linear byte ranges; textures carry format, dimensions, sample count, usage set, memory layout and, where the family supports it, compression or sparse metadata. Scanout, sharing, rendering, blit source, blit destination, video reference and protected usage are explicit capabilities admitted separately, and a usage absent from the object fails command validation even when every other fact is exact. Formats are exact: there is no lossy implicit conversion for protected or scanout content. Texture format, dimension, sample, layout and compression metadata are retained exactly after family validation — portable kernel validation does not reinterpret family-private layouts, and family validation does not substitute for kernel evidence.
        """#)

        DocText(#"""
        Resource admission composes the live context proof, the charged process allocation, the exact object-local extent, the device-local Memory object and device identity where applicable, the explicit usage capabilities and the operation-class authority as one step. Command validation then resolves the object again — same context, exact operation class, current entitlement intersection — and denies absent usage, foreign contexts, stale generations, removed objects and authority lost to a tightened ceiling. Scanout, rendering and blit usage require the render class; video reference use names decode or encode exactly; protected usage requires the protected class. Objects close to new work immediately at destruction while their memory, translation and execution uses drain behind exact completion evidence, so closing the last client reference never releases device memory early (section 22.6 rule 1).
        """#)

        DocText("Video objects are explicit admissions").docHeading(1).tocID("video-objects")

        DocText(#"""
        Video decode and encode never treat codec state as ambient memory. A bitstream input is an explicit buffer admitted in the bitstream-input role with device-read access, and an encode bitstream output is admitted in the bitstream-output role with device-write access. Entropy state is an explicit buffer admitted with device-read and device-write access. Reference frames, reconstruction buffers, encoder input images and decoder output images are textures carrying the video-reference usage, dimensions inside the session's admitted resolution range and exactly the session's output format where they are output images. The family decides which of these explicit roles one codec operation needs; portable admission already refuses impossible storage kinds, missing device directions, wrong formats, foreign contexts, stale session generations and crossings of the protected boundary.
        """#)

        DocText(#"""
        `KMetalVideoObjectTable` makes the lifetime of those roles exact. Admission resolves the live session and resource in one serialized composition, freezes the object facts as private evidence and retains the underlying buffer or texture before publication. Closing the client's resource reference therefore cannot free memory the session still names. Closing the video object ends resolution immediately, while the resource retention remains until submitted device work and the family's reference, reconstruction, entropy and firmware references have drained. Reference capacity counts open reference-frame admissions only: closing one releases capacity at once, but never releases memory early.
        """#)

        DocText(#"""
        Session teardown is proportional to the work it owns. The table keeps intrusive per-session object links, so reset or session close visits exactly that session's live admissions and never scans unrelated objects or sessions. This matters at codec scale: reference frames and reconstruction state can number in the thousands, yet ending one session must remain bounded by that session's ownership and independent of driver history.
        """#)

        DocText("Programs are frozen evidence").docHeading(1).tocID("programs")

        DocText(#"""
        A driver holds no compiler. Source text, intermediate code and unverified machine code are refused by form — not validated and rejected, but inadmissible as shapes (section 22.5 rule 4). A device program exists only as a verified frozen binary whose nonzero verifier identity and digest match the adapter's exact family and revision and one engine the adapter actually has. The evidence bytes must resolve as executable, device-readable memory of a buffer of the admitting context, and admission holds that buffer's memory until the program is released, so closing the buffer cannot reuse memory the program still names.
        """#)

        DocText(#"""
        The same boundary serves GPUs, NPUs and other accelerator engines (section 22.11 rule 2): compute is the generic accelerator execution surface, and family-private command encoding and hardware-limit validation stay in the family backend. A neural-network or tensor program is exactly as inadmissible in unverified form as a shader — family code identifies the compiler backend that produced the binary, and the verifier identity is what binds the binary to that backend rather than to a claim in the submission. Device-local object IDs are local to one authenticated context; they are never capabilities, host addresses, GPU physical addresses or stable across process death, context reset, slot restart or epoch changes. Pipelines freeze the exact facts of their programs at admission, so a command can carry frozen pipeline evidence without reinterpretation at execution time.
        """#)

        DocText("Validation on private copies").docHeading(1).tocID("private-copies")

        DocText(#"""
        Every rule above operates on private copies (section 22.5 rule 3). Before publishing work the driver validates, under the object and slot lifetimes: the authenticated client process and context epoch, the local object IDs and usage rights of every source and destination, memory backing, alignment, size, format and disjointness, the command's engine class and family opcode set, every wait and signal timeline value, the deadline and work-interval identity, and the queue memory and doorbell binding. Shared-memory bytes are transport, never trusted command evidence — which is why the registries resolve kernel proofs rather than reading object state out of memory a client can write. Validation that happens on bytes the client still controls is no validation at all, because the client can rewrite them between check and use.
        """#)
    }
}
