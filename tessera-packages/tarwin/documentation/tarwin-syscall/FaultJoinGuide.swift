import DocKit

/// Conceptual guide to the architecture-to-memory/exception fault join:
/// how decoded machine faults become exact TarwinMM page-fault evidence and
/// canonical section 11.4 exception causes on all three architectures.
@DocPage(title: "Tarwin fault joins", path: "tarwin/syscall/fault-join")
enum FaultJoinGuide {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        A user fault crosses three ownership boundaries before it becomes an exception message: the architecture port decodes machine evidence, the memory manager decides whether the access can be satisfied, and the object layer delivers the canonical cause. The fault-join package is the single composition point between them. It exists because the architecture ports deliberately stay below the memory manager and carry matching raw access, origin and cause tags: without one central revalidation, every kernel composition would either duplicate unsafe raw conversions or guess exception causes, and two compositions would disagree about the same fault.
        """#)

        DocText("Why a join at all").docHeading(1).tocID("why-a-join")

        DocText(#"""
        Tarwin section 13.5 requires architecture faults to enter the memory manager as exact address, access, origin and cause evidence, while section 11.4 requires the resulting user exception cause to be exact. Neither the architecture port nor the memory manager can make that join alone. The port cannot import the memory manager without inverting the dependency order the kernel is built in; the memory manager cannot know what an aarch64 guarded-control-stack fault or an x64 shadow-stack page fault means. The join is therefore a package of its own, below no trap composition and above no policy: it converts representations and nothing else.
        """#)

        DocText(#"""
        Every conversion goes through the canonical raw-value constructor rather than an assumed equivalence. Because the architecture enumerations are closed, a value the canonical memory-fault contract does not know is future-version evidence, and it fails closed as malformed evidence instead of being silently coerced into a cause the specification never named. This is what keeps a newer machine or a mistaken decoder from inventing user-visible authority.
        """#)

        DocText("Memory faults").docHeading(1).tocID("memory-faults")

        DocText(#"""
        A decoded aarch64, x64 or rv64 memory fault becomes TarwinMM's page-fault input field by field: access, origin and cause are each revalidated, and the faulting address passes through unchanged. Architecture-only refinement evidence does not alter that tuple. An x64 protection-key fact changes nothing the memory manager resolves, because the access was forbidden by memory protection either way. The shadow-stack fact is different: it is control-flow evidence the architecture has already proved, so it travels beside the fault and takes precedence over every memory-layer cause when the fault cannot be satisfied.
        """#)

        DocText(#"""
        When the memory manager cannot satisfy the fault, resolution distinguishes three unlike kinds of authority. An ordinary missing, permission or tag-check failure is exact user fault evidence and becomes the matching exception cause. A guard below a mapping is a stack overflow only when the guarded mapping is the faulting thread's own stack; every other guard is an unmapped user-memory access, because treating any guard page as a stack overflow would let one thread's fault accuse another thread's growth. A backing failure is not an exception cause at all: the mapping permitted the access and backing supply failed permanently, so the composition must route it through backing-error or memory-error policy rather than blame the faulting thread or invent hardware evidence.
        """#)

        DocText(#"""
        The virt coordinator's exception values repeat the same kind encoding while intentionally staying independent of the object layer. The join revalidates that encoding into canonical form before resolution, so a coordinated fault and a directly decoded fault produce identical causes for identical evidence, and malformed coordination input resolves as malformed evidence rather than a guessed exception.
        """#)

        DocText("Control faults").docHeading(1).tocID("control-faults")

        DocText(#"""
        Section 11.4 names one synchronous-fault family: alignment faults, undefined instructions, breakpoints, traps listed in the trap-site table, pointer-authentication and control-flow faults, tag-check faults and shadow-stack faults. Everything in that family that is not demand-pageable memory evidence never enters the memory manager at all. The control join resolves the architectural user-fault classification of each port to the canonical cause through one API per architecture, with identical outcomes for identical evidence on all three.
        """#)

        DocText(#"""
        The trap-site table applies only to trap-instruction-capable kinds. A hit proves the faulting program counter is a registered trap instruction, and a nonzero table code is the trap's own runtime code. A zero code cannot name any runtime check under the wire contract, so it falls through to the plain architectural cause rather than producing malformed exception evidence. Memory, alignment, control-flow and tag-check kinds never consult the table: their cause is architectural, and a coincidental program-counter collision with a trap site of an unrelated image must not rewrite it.
        """#)

        DocText(#"""
        The join keeps two distinctions the architectures blur. The architecturally merged debug classes — breakpoint, watchpoint, software-step and breakpoint instructions — collapse to the one debug-class cause the canonical enumeration carries, because Tarwin exposes no user watchpoint machinery. And an architectural control-flow violation is not proof of a user runtime check: the same forward-edge mechanism guards every user image, so it resolves as control-flow evidence without a runtime code. Kinds the specification does not name — arithmetic traps, floating-point access failures, physical memory-access faults, security-violation classes, unsupported execution states, unknown future encodings and memory faults misrouted past the memory manager — resolve as explicit unmapped evidence whose crash policy the composition owns, never as a silently coerced user exception.
        """#)

        DocText("Scale posture").docHeading(1).tocID("scale")

        DocText(#"""
        Every conversion is constant-time field revalidation: no scan, no allocation, no dependence on the number of threads, mappings or faults in flight. This matters because the join sits on the trap path of every user fault the machine takes. The tests pin the behavior that can diverge: architecture and virt parity, guard ownership, shadow-stack precedence, trap-site precedence, zero-code fall-through, backing-failure refusal, misrouted memory faults and constant-time cost at scale. The package compiles with strict memory safety under the kernel profile.
        """#)

        DocText("Composition boundary").docHeading(1).tocID("composition")

        DocText(#"""
        The remaining responsibility is wiring, not semantics. A trap composition decodes the machine fault with its architecture port, joins memory evidence into the memory manager through these conversions, and resolves an unsatisfied fault or a control fault into the canonical cause before exception delivery. Unmapped evidence is crash evidence the composition owns; it is never a named user exception. A composition that re-decides any of these mappings beside the join has not configured the boundary differently — it has forked the ABI, because the cause a user exception carries is part of the wire contract.
        """#)
    }
}
