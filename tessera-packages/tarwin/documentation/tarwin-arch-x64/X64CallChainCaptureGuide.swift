import DocKit

/// Conceptual documentation for x64 frame-pointer and user shadow-stack
/// call-chain capture.
@DocPage(title: "x64 call-chain capture", path: "tarwin/arch-x64/call-chain-capture")
enum X64CallChainCaptureGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        Tarwin performance samples and stopped-thread diagnostics need call chains without allocating inside the kernel and without trusting memory that belongs to the sampled thread. The x64 architecture package supplies the machine half of that operation: the exact frame-pointer layout, canonical-address validation, monotonic stack ordering, user shadow-stack windowing and bounded caller comparison. The trace package remains the owner of session authority, executable-image membership, sample records and the decision of which backend a sample uses.
        """#)

        DocText("Frame pointers are machine evidence, not a copy of memory").docHeading(1).tocID("frame-pointers")

        DocText(#"""
        An ordinary x64 frame record is two qwords: the caller's frame pointer at `[rbp]` and the return address at `[rbp + 8]`. That layout is simple enough to be dangerous when treated as a raw memory walk. A thread can make the pointer cycle, point outside its stack, point at unmapped memory or manufacture a chain through another address half. `x64WalkFrameChain` therefore proves alignment, canonical-address half, complete-record containment and strict upward monotonicity before following a frame. Because x64 stacks grow downward, an older frame must be at a higher address; strict monotonicity also excludes cycles without a visited table or allocation.
        """#)

        DocText(#"""
        The walk's output begins with the sampled instruction. Every following word is a caller return address that passed nonzero and canonical-half validation. Output storage is supplied by the caller, and a full buffer is reported as capacity exhaustion rather than corruption. A malformed frame or unreadable word is never included as if it were evidence. The memory reader is a composition-owned recoverable copy boundary; the architecture walker never dereferences user memory directly and never treats a failed read as zero.
        """#)

        DocText("User shadow stacks are a separate chain").docHeading(1).tocID("shadow-stacks")

        DocText(#"""
        CET gives user mode an architectural return-address stack. A user CALL stores the return address at the next lower qword and RET consumes it upward, so a stopped thread's active chain is the contiguous qword window from its user shadow-stack pointer up to the shadow stack's end. `X64UserShadowChainWindow` validates that window's alignment, ordering and canonical user-half placement. `x64WalkUserShadowChain` then reads entries toward the end and admits every nonzero canonical user address, including an odd address, because x64 instructions have variable length and return addresses need not be aligned.
        """#)

        DocText(#"""
        Supervisor shadow stacks are deliberately outside that ordinary walker. They also carry context-switch restore tokens and saved previous-stack machine state, so their words cannot be interpreted as one uninterrupted user-style return chain without the kernel switch path's exact state. Sampling kernel control flow remains a composition problem that must use the appropriate frame or privileged-switch evidence rather than pretending those token words are ordinary callers.
        """#)

        DocText("The comparison is evidence, not policy").docHeading(1).tocID("comparison")

        DocText(#"""
        Frame-pointer and shadow chains can corroborate one another where both exist, but they are not interchangeable. A frame chain depends on the image's frame-pointer discipline; a shadow chain is architectural return-edge state. `x64CallerChainsAgree` compares one zero-based caller position after accounting for the frame chain's leading sampled instruction and reports nil when either chain has no evidence at that position. It does not decide whether a mismatch truncates a chain, selects the shadow backend or invalidates a sample. That policy belongs to the trace session, which also knows the image capabilities and the requested sample backend.
        """#)

        DocText(#"""
        Host tests pin complete walks, empty frame and shadow chains, malformed ranges, cross-half returns, unreadable memory, capacity boundaries, exact read counts and a 1,024-frame scale shape. They prove the walk algebra and termination behavior. They do not prove that a live CPU's shadow-stack contents match a particular compiler's frames; that evidence belongs to target probes and the composed performance-session path.
        """#)
    }
}
