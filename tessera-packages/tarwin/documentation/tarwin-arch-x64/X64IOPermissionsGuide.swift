import DocKit

/// Conceptual documentation for the x64 task-state I/O permission bitmap.
@DocPage(title: "x64 I/O permissions", path: "tarwin/arch-x64/io-permissions")
enum X64IOPermissionsGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        x64 I/O ports are a separate architectural address space; page permissions cannot express them. In long mode the processor consults the current task-state segment's I/O permission bitmap for a user-mode port access when IOPL does not already permit it. A clear bit permits the port and a set bit refuses it with #GP. Tarwin's architecture package owns exact serialization and mutation of that bitmap and the thread-switch publication of a thread's rights into the CPU's task-state segment. Port ownership, driver entitlements and the policy decision of which thread may hold which ports remain composition work.
        """#)

        DocText("Only complete bitmaps are composed").docHeading(1).tocID("complete-bitmaps")

        DocText(#"""
        The architecture permits partial I/O bitmaps, but their edge behavior is a trap for policy: a two- or four-byte IN or OUT that crosses the end of the bitmap has semantics no driver contract should depend on. Tarwin therefore composes only two shapes. A 104-byte TSS with descriptor limit 103 has no bitmap and permits no user port. A complete TSS has all 8,192 permission bytes immediately after those 104 bytes, followed by the required all-ones terminator byte, for descriptor limit 8,296. Intermediate limits are malformed composition, not a smaller grant.
        """#)

        DocText(#"""
        Initialization is fail-closed: every permission bit and the terminator are set. Composition clears exactly the ports owned by the thread that may run user code on the CPU. The terminator is checked before every read, mutation or copy; if it has been corrupted, the bitmap is malformed evidence and no partial repair is attempted.
        """#)

        DocText("Access width is part of the permission").docHeading(1).tocID("access-width")

        DocText(#"""
        The processor checks every port byte touched by an IN or OUT. A four-byte access is not equivalent to permission on its first port. `x64IOPortAccessAllowed` consequently requires every byte in the contiguous span to be clear, rejects widths other than one, two or four, and rejects a wide access that would wrap beyond port 65,535. This matches the architectural behavior drivers rely on while keeping wraparound machine behavior out of Tarwin's contract.
        """#)

        DocText(#"""
        Range mutation uses the same model. It validates the complete range before changing a bit, writes whole bytes where possible and preserves neighboring permissions in partial bytes. An overflowing or malformed range touches nothing. Copying a bitmap requires two non-overlapping complete images because the architecture layer does not invent memmove ordering semantics for overlapping copies.
        """#)

        DocText("Publication is separate from serialization").docHeading(1).tocID("publication")

        DocText(#"""
        `x64WriteTSSWithIOPermissions` writes the base TSS and the fail-closed bitmap in one contiguous caller-pinned image, but hardware does not use it merely because the bytes exist. Publication requires the matching complete-bitmap descriptor limit in the GDT and a task-register reload owned by CPU or thread composition. That separation keeps byte serialization testable while leaving live CPU state transitions validate-then-write at their real owner.
        """#)

        DocText("The thread switch publishes rights, not copies by default").docHeading(1).tocID("thread-switch")

        DocText(#"""
        A thread's port rights travel with it as a permission bitmap in pinned composition memory, while the CPU executes user port accesses against the bitmap inside its own TSS. The context switch must therefore publish the incoming thread's rights before that thread returns to ring three. Copying 8,192 bytes on every switch would tax the common case for the rare one: port-owning threads are signed driver services, and most threads own no port at all. The architecture offers an exact cheaper form because the I/O-map base in TSS bytes 102 and 103 is itself architectural state. When the base is greater than or equal to the descriptor limit the processor consults no bitmap and refuses every user port access at IOPL zero, so a rightsless thread is installed by one two-byte store of the deny-all base with no copy at all. Only a port-owning thread pays the bitmap copy, and the activating base write is the install's last mutation: the hardware-visible state is always the complete previous state or the complete new one, never a new base over half-copied permission bits.
        """#)

        DocText(#"""
        `x64SwitchIOPermissions` performs that install over the CPU's complete serialized TSS. The copy operation is itself the source validation, refusing a wrong byte count, a corrupted terminator and overlapping storage before its first store, so malformed rights evidence leaves the outgoing state untouched rather than torn. A thread whose rights cannot be validated must never run user code with partially applied port permissions. Only the two architecturally exact base values are publishable: the fixed in-segment bitmap offset and the deny-all base. An intermediate base would make the processor permission-check the TSS's own bytes or truncate wide accesses into edge semantics no driver policy may depend on.
        """#)

        DocText("IOPL is never part of the answer").docHeading(1).tocID("iopl")

        DocText(#"""
        The bitmap decision is only sound because the frame's privilege shape cannot bypass it. A nonzero IOPL would permit every user port access regardless of the bitmap and would hand ring three control of the interrupt flag through POPF. `X64TrapFrame.canResumeUser` therefore proves the protection shape of a resuming user frame exactly: IOPL clear, nested-task clear and virtual-8086 mode clear, beside the architectural fixed-one bit. Entry captures flags the hardware itself constrained, but a frame that was repaired or reconstructed must not carry ring-zero execution state back to user mode. The kernel debugger's flag writes already exclude these bits; the resume proof is the fail-closed boundary underneath every mutation path.
        """#)

        DocText(#"""
        Host tests cover initial refusal of every port, exact partial-byte range behavior, malformed-range non-mutation, terminator corruption, wide-access edges at the top of the port space, copy overlap refusal, complete TSS placement, the deny-all install's freedom from copying, exact replacement of one thread's rights by another's, refusal of non-publishable base values, the activating publication's complete-shape requirement, a flat-cost switch history and the user-frame protection shape at resume. They are behavioral evidence for the serialization, permission algebra and switch machinery. A QEMU or hardware probe is still needed for live user-mode delivery once composition publishes the first real port grant.
        """#)
    }
}
