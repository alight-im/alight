import DocKit

/// Conceptual guide to the Tarwin Swift kernel profile and the kcore-hosted
/// checker. It explains what each gate proves, how the context vocabulary is
/// written in Swift, and how package authors should react to diagnostics.
@DocPage(title: "Swift kernel profile", path: "tarwin/kcore/kernel-profile")
enum SwiftKernelProfile {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText(#"""
        The Swift kernel profile is the contract that lets Tarwin write kernel mechanism in Swift without importing the behavior of a hosted Swift process. Kernel code is Embedded Swift, compiled with implicit allocation disabled, strict memory safety and complete strict-concurrency checking where the package or image gate applies it. Only the Embedded Swift core library and the kernel's own machine support may link into the image. The profile is therefore not a style preference: it is the boundary that makes allocation, blocking, floating-point state, unwinding, data-race discipline and stack use auditable.
        """#)

        DocText(#"""
        kcore owns the portable checker tarwin-kernel-check and the fixed-storage static stack analysis used by the architecture stack-depth tools. The checker is a host build tool; it is never linked into the kernel. The mechanisms it checks are used in kernel code, but the checker itself may use host facilities because its job is to read compiler output before the image is optimized and linked.
        """#)

        DocText("Context vocabulary").docHeading(1).tocID("context-vocabulary")

        DocText(#"""
        Swift has no user-defined declaration attribute suitable for this contract, so kernel code states facts with semantics strings that survive into SIL: @_semantics("tarwin.context.any") for @AnyContext, @_semantics("tarwin.context.sleepable") for explicit sleepable code, @_semantics("tarwin.floatingpoint") for @KernelFloatingPoint, @_semantics("tarwin.floatingpoint.save") and @_semantics("tarwin.floatingpoint.restore") for the section 12.10 bracket's entry points, and @_semantics("tarwin.recursion.bound.N") for a stated recursion bound. tarwin.context.any.asserted is an escape hatch that states the context without asking the checker to prove the body; it is evidence debt and must be justified by the composition that uses it. Because the debt may sit in a dependency module the composition reads only as SIL, the checker emits its exact inventory with --emit-context-debt: one row per trusted symbol, distinguishing the semantics attribute form from the foreign anycontext annotation form, so a composition audits what it is trusting rather than grepping the sources it happens to own. The Embedded Swift core library's assumed context is not debt; it is the compiler's contract under section 8.2.
        """#)

        DocText(#"""
        An unannotated Swift function is sleepable by default. This deliberate bias means forgetting the annotation never widens what interrupt or nonblocking code may call; it merely makes ordinary kernel code unavailable to @AnyContext until the author states and proves the narrower contract.
        """#)

        DocText(#"""
        Assembly and C symbols cannot carry Swift attributes. Annotation files state anycontext <symbol> for foreign routines that never block, entry <symbol> for an assembly entry that transfers control to Swift where blocking is impossible, and fpsave <symbol> or fprestore <symbol> for an assembly routine that performs one half of the floating-point bracket. An entry with no analysed Swift definition is refused because the build has no body on which to prove the rule.
        """#)

        DocText("TARWIN-K0001: blocking context").docHeading(1).tocID("context-rule")

        DocText(#"""
        TARWIN-K0001 is the context and sleeping-allocation rule. @AnyContext code may call @AnyContext code, permitted Embedded Swift core routines, annotated foreign routines, an @AnyContext protocol requirement, or a non-escaping function parameter whose caller supplied the body under the checked closure rule. An escaping function parameter is not a declared context: it may outlive the call that supplied it, so invoking one in @AnyContext is refused exactly like invoking an unknown stored closure. It may not construct KernelAllocationContext.sleepable: forwarding a caller-supplied allocation context is allowed because the context is then the caller's provenance, but creating the sleeping value inside nonblocking code is the point at which sleeping allocation originates.
        """#)

        DocText(#"""
        Closures, defer bodies, default arguments, stored-property accessors, witness thunks and compiler-synthesized functions are not independent context roots. The checker accounts them as part of the functions that reach them. A non-escaping closure passed to an @AnyContext function is checked as @AnyContext code wherever the closure was written; that is what makes withLock-style composition possible without giving every closure a spurious public annotation. The same rule applies through dynamic dispatch when the requirement declares @AnyContext, when the closed program shows every reachable implementation is @AnyContext, or when a locally formed function value statically denotes the @AnyContext consumer even though the application itself remains indirect. A sleepable requirement is not strengthened by one fast implementation. Provenance may pass through ordinary SSA copies, a compiler-generated local stack slot when the slot has one consistent store and its address does not escape, and the captures of a reabstraction partial application; if the checker cannot name the function value being passed, the pass is refused rather than trusted. Every witness of an @AnyContext requirement is checked as @AnyContext code because a generic caller sees only the requirement.
        """#)

        DocText(#"""
        Function-value discipline is deliberately narrow. A direct function_ref call is a direct call even though SIL represents the callee as an SSA value. Once thin_to_thick_function, thick_to_thin_function, convert_function, convert_escape_to_noescape, partial_apply, copy_block, copy_block_without_escaping or one of the differentiation function-value instructions forms a function value, applying that value is not a direct call. Provenance conversions preserve the non-escaping bit and the identity of the body written at the call site, so representation changes cannot launder a sleeping closure past the pass-site check. Only a value representationally identical to a parameter declared non-escaping at the function boundary may be invoked as that parameter: convert_escape_to_noescape does not retroactively create the caller-side obligation for a parameter declared escaping, and a partial application is a new compiler-formed object even when it captures the parameter. An @AnyContext primitive may forward that exact parameter to another @AnyContext primitive because every caller of the first boundary already owed the closure proof; a sleepable forwarder cannot make that claim and is still refused. Loading a function value back from memory keeps provenance only while the checker can prove one consistent store to a local slot whose address does not escape; an ambiguous or escaped slot is refused for the same reason. This prevents a sleeping callee from being laundered behind storage that the whole-program context proof cannot inspect.
        """#)

        DocText("TARWIN-K0002: recursion").docHeading(1).tocID("recursion-rule")

        DocText(#"""
        TARWIN-K0002 rejects recursion without a stated static depth bound. Direct recursion needs a bound above one. A cycle through several functions is admissible only when every member states a bound; stack analysis charges each member's worst frame multiplied by that bound, so no interleaving can produce more activations than the certified charge. The call graph is closed-world rather than merely textual: witness-table and vtable dispatch contributes the implementations it can reach, and a locally formed function value contributes the target its provenance denotes even though context checking still treats applying the value as indirect. A cycle member with no stated bound invalidates the analysis rather than receiving an optimistic approximation.
        """#)

        DocText(#"""
        The checker emits activations annotations for the stack-depth tools. Those annotations are not permission to recurse arbitrarily. They are a contract between the programmer, the context checker and the static depth proof; if the call graph changes so the bound is wrong, the image build must fail rather than silently certify a smaller stack.
        """#)

        DocText("TARWIN-K0003: unsafe invariants").docHeading(1).tocID("unsafe-rule")

        DocText(#"""
        TARWIN-K0003 requires every unsafe expression to carry a nearby comment containing Invariant:. The comment belongs on the expression line, the first line of its statement, directly above that statement, or directly above an enclosing block up to the function, initializer, subscript or property. Multiline declarations and control statements keep that association when their opening brace is on a following line; formatting cannot move an unsafe access outside the invariant that was written for it. A comment on a type covers nothing because type layout does not by itself prove the lifetime, pinning, exclusivity, alignment or bounds of one access.
        """#)

        DocText(#"""
        The required comment is meant to be read with the access. A useful invariant names why the pointer is valid, who owns it, why the extent is in bounds, what serialization protects it and how long those facts hold. Repeating a generic sentence is not evidence; the point is to make the uncheckable part of strict memory safety explicit at exactly the place a reviewer or later invariant change must see it.
        """#)

        DocText("Floating-point and vector state").docHeading(1).tocID("floating-point")

        DocText(#"""
        Floating-point and vector types are confined to @KernelFloatingPoint functions and the closures written in them. The checker enforces the source-level type boundary in SIL, while package and architecture gates inspect generated objects or linked images for vector-register instructions. Both are necessary: source types do not prove what the code generator emitted, and a disassembly scan cannot explain whether a register use is part of the architected lazy-state save path.
        """#)

        DocText(#"""
        The marking alone is not the rule. Section 12.10 requires a marked function to bracket its use with the lazy save of the current user floating-point and vector state and to restore that state before any return, so the checker also holds the marking to the bracket. The bracket's entry points declare themselves: a Swift implementation carries @_semantics("tarwin.floatingpoint.save") or @_semantics("tarwin.floatingpoint.restore"), and an assembly routine is stated in an annotation file as fpsave <symbol> or fprestore <symbol>. A program that declares no complete bracket cannot satisfy the rule at all, so every marked function in it is refused rather than the marking being accepted as decoration. Over a declared bracket the checker reads the function's SIL basic blocks and terminators as a control-flow graph and follows the three bracket states — before save, inside the bracket and after restore — through every path, including merges and loops. A conditional branch or switch terminator whose discriminant is compile-time exact, whether spelled as a literal, computed by exact fixed-width integer builtins or the concrete fixed-width integer operations of the core library in either their direct spelling or the indirect protocol/generic calling convention, or reconstructed through local memory, contributes only the successor edges that value can take; an opaque discriminant keeps every edge, so constant-decided control flow neither invents violations on paths that cannot execute nor hides the violation on the one path that can. A conditional path that never uses vector state may omit the whole bracket; a path that uses it must save first, and every path that leaves while a save is active must restore first. Merely forming a function_ref to the save or restore is not the bracket: the function value must be applied on that control-flow path, with statically known indirect provenance counted as the invocation it denotes. Use before the save, use after a restore and a control-flow path returning with the save unrestored are each refused. A return that hands a floating-point result to the caller is still use the type rule counts everywhere, but it is not evidence of misordering, because a correctly bracketed body restores before it returns.
        """#)

        DocText(#"""
        This is the checkable core of the bracket rule, not a proof of it. What static control flow can refuse — no bracket at all, a save or restore never performed, use outside the bracket, a conditional path around either half and a cyclic path that returns to use after restore — it refuses; what it cannot see stays with the composition. The bracket operations themselves must be safe under nesting and interrupted kernel execution, kernel floating-point state must never leak into a user frame, and a bracket hidden behind an opaque function value remains the composition's contract to enforce. The scan's value is that the unbracketed cases are exactly how kernel vector state corruption has historically entered kernels: a path that uses vector registers with no save at all.
        """#)

        DocText(#"""
        General kernel code is compiled for general-purpose registers on architectures that offer such a mode. The lazy floating-point state machinery exists so a kernel path that genuinely needs vector or floating-point computation brackets it explicitly rather than corrupting the interrupted thread's state. An object scan that passes merely proves absence outside the allowed routines; it does not prove a bracket is correctly composed.
        """#)

        DocText("Checker cost discipline").docHeading(1).tocID("checker-cost")

        DocText(#"""
        The checker itself is held to the same cost discipline as the primitives it checks, because it runs in every kernel build over real compiler output. Violation accounting is iterative rather than recursive: an explicit machine on the heap walks each body once, pausing at inherited-context dependencies until they are computed, so deep reabstraction-thunk and accessor chains cannot exhaust whatever small thread stack a test runner or build daemon offers. Bodies shared through the call graph are memoized as persistent concatenations shared by reference, never copied into every frame that reaches them; the final report is one in-order traversal of that structure that emits each diagnostic at its first occurrence. Floating-point bracket analysis is a finite three-state dataflow worklist over the blocks the compiler already printed: a block is reinterpreted only when its input gains one of the three states, so cost follows the printed graph rather than a loop’s dynamic trip count and a malformed terminator fails closed instead of exempting the function. A chain's cost is therefore its length, not its length copied into every link, and the scale tests pin this by measuring the same accounting at depths an order of magnitude apart.
        """#)

        DocText("Unwinding and machine-code gates").docHeading(1).tocID("machine-code")

        DocText(#"""
        The kernel is built without unwind tables. Package profile gates reject .eh_frame and exception-table sections in objects, and the linked image discards or rejects the corresponding sections. This is not an optimization. A kernel panic, trap or fault path cannot depend on hosted exception unwinding or runtime personality routines.
        """#)

        DocText(#"""
        Machine-code scans also look for floating-point and vector registers in objects compiled for general-purpose registers. They complement, never replace, the architecture's own feature admission and hardening evidence. A clean scan does not prove correct MMIO barriers, cache maintenance, translation invalidation or interrupt controller behavior.
        """#)

        DocText("Stack-depth evidence").docHeading(1).tocID("stack-depth")

        DocText(#"""
        Section 8.3 requires a worst-stack proof, not a measurement of whatever boot happened to run. kcore's analyzer consumes compiler-supplied frame sizes and call edges in fixed workspace, validates every endpoint, handles bounded recursion through strongly connected components, computes exact worst depth under that input and applies the eighty-percent stack budget without rounding drift.
        """#)

        DocText(#"""
        The missing input is as important as the analyzer. If compiler frame or call-graph data is incomplete, if an assembly entry is missing, or if code the linker keeps is not represented, the result is not a whole-kernel proof. Code discarded before the measurement does not need stack budget, but every retained path does.
        """#)

        DocText("Interpreting evidence").docHeading(1).tocID("evidence")

        DocText(#"""
        A package-local check-kernel-profile run proves that the checked sources satisfy the rules under the exact compiler invocation used. The whole-image tarwin-kernel-check run is stronger because contexts cross module boundaries: an @AnyContext function in one module is only as safe as the callee it reaches in another. A body-less declaration from another user module is therefore treated as sleepable evidence debt, never as a core-library routine; only the compiler's Embedded Swift core-library manglings, including the nonblocking atomic symbols of the compiler's admitted freestanding Synchronization module, receive that assumption. If a diagnostic names a missing dependency module, the correct repair is to include that module's SIL in the check, not to annotate around it. Neither run is proof that the kernel boots, that a production scheduler backend implements the required atomic wait semantics, or that hardware accepted the image.
        """#)

        DocText(#"""
        Diagnostics must be fixed at their root. Do not annotate a callee anycontext unless its body can keep that context; do not widen a pending list; do not convert a function-value call into a global merely to hide provenance; do not use tarwin.context.any.asserted to silence a body that can be checked. The profile is valuable only because these boundaries are exact when the kernel is composed.
        """#)
    }
}
