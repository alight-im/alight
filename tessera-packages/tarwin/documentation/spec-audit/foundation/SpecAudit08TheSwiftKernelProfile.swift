import DocKit

/// Specification audit for §8, The Swift kernel profile. Status: Partial.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 14384–15421.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§8 The Swift kernel profile — Partial", path: "tarwin/spec-audit/foundation/08-the-swift-kernel-profile")
enum SpecAudit08TheSwiftKernelProfile {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Partial")
            .docAttribute("audit-status", "partial")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 14384–15421. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "14384-15421")
            .docAttribute("audit-source-sha256", "84fc3bb623ae897b605baa6dde0ee02e4213ef900f1e6a1b14b8c98064bc37fd")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17338 (the change of 17338, NET-114; read, not run), §8.1.
          `TcpListener` joins the allocation-free network compile set. Promotion
          memory is now supplied through a nonescaping composition factory rather
          than allocated by the listener, Fast Open authority is reduced to
          issue/valid operations over composition-owned key memory, and the hosted
          compatibility surface allocates per-connection slabs outside the profile.
          The checker holds the listener allocation-free for all three targets. The
          pump/worker owner graph, MPTCP pipe, Ethernet link and endpoint mailboxes
          remain outside the complete kernel-profile conversion, so the network
          module as a whole is still not embedded-kernel evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "14386-14395")

        DocMarkdown(#"""
        Folded at 16204 (the changes of 16162, 16169, 16179, 16187 and 16196; read,
          not run), §8.1. Platform testing now wires the portable kernel-profile
          checks and the remaining subsystem gates rather than leaving them as
          package-local evidence. `TarwinTimeDeep` and its instantiation object are
          held to the machine-code rules on every target — no unwind tables and no
          floating-point or vector register in the general-registers aarch64 object —
          recorded centrally as TS-174 after its package identifier collided with
          TS-173. The network `PingTracker` conversion adds another allocation-free
          owner-storage component. These are compile and harness gates, not proof that
          the linked kernel image is allocation-free end to end. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "14397-14406")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 16156 and 16159; read, not run), §8.
          `TarwinSyncAdvanced` is now held to the freestanding kernel-profile compile
          boundary instead of being only host-tested Swift, closing one
          architecture-gated instantiation hole in the synchronization package. KCore's
          atomic pointer forms cover the missing ordering combinations, so
          kernel-profile code no longer has to weaken or over-order an operation
          because the portable vocabulary lacks the exact form. This is
          compile/mechanism evidence, not proof that every package using those forms is
          itself allocation-free or instantiated in a kernel. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "14408-14416")

        DocMarkdown(#"""
        Folded at 15225 (the changes of 15176 and 15214; read, not run).
          `tarwin-ipc/tests/check-kernel-profile.sh` compiles `TarwinIPC`,
          `TarwinIPCChannels` and `TarwinIPCObservers` for all three kernel
          targets with strict memory safety, the kernel checker, `-no-allocations`,
          no unwind tables and the aarch64 general-registers object check
          (`tests/check-kernel-profile.sh:1` to `:13`, `:42` to `:57`, `:59`
          to `:88`); the portable IPC sources are now explicitly `@safe` or mark
          every unsafe construct (for example
          `Sources/TarwinIPCChannels/ChannelPair.swift:10`). This is a meaningful
          source-level gate, but it is still a package script rather than evidence
          that the linked kernel image runs the same check. Separately, rv64's
          assembly annotations now declare `tarwin_rv64_exception_dispatch`
          any-context while excluding `tarwin_rv64_thread_work`, matching the
          composition's semantics annotation
          (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/kernel-profile.annotations:1`
          to `:12`; `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchRv64.swift:643`
          to `:645`). No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "14418-14434")

        DocMarkdown(#"""
        Folded at 14096 (the change of 14006; read, not run):
          `SignalRegistry`'s observer lists now live in initialized
          `SignalObserverStorage` optional payloads inside `IPCPinnedSlab`
          (`tarwin-ipc/Sources/TarwinIPCObservers/SignalRegistry.swift`), rather
          than in raw memory the registry initializes and deinitializes by hand.
          The fixed-capacity ownership is unchanged; the conversion is
          strict-memory-safety representation hygiene for kernel wait state. No
          composed kernel creates the registry or routes `Object.waitAsync`
          through it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "14437-14445")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13714; read, not run): `TimerTable` now
          holds its fixed-capacity slots in `IPCPinnedSlab` rather than an
          allocating owner, including the inline heap storage used for exact,
          window-end and wake-end ordering. This continues the strict-memory-safety
          conversion of kernel wait state; it is representation hygiene, not new
          timer semantics or composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "14447-14452")

        DocMarkdown(#"""
        Folded at 13693 (the changes of 13671 and 13677; read, not run): queued
          service waits and port completion waits in `tarwin-ipc` now use explicit
          memory-safe owner storage, continuing the kernel-profile conversion of
          §16's wait state. This is source hygiene evidence only; no composed kernel
          reaches those waits. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "14454-14458")

        DocMarkdown(#"""
        Folded at 13659 (the changes of 13625 and 13650; read, not run): the
          update measurement and platform train-authority unsafe calls now state
          their pinning, exclusivity, validity and disjointness invariants at the
          call sites, and the power kernel's energy, thermal and wake-source spaces
          carry strict-memory-safety invariants for their pinned state and lock-held
          accesses. These are audit-useful profile hygiene changes; they do not
          compose the update or power spaces into a kernel image. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "14460-14466")

        DocMarkdown(#"""
        Folded at 13568 (the changes of 13360, 13434, 13442, 13469, 13499,
          13524, 13531, 13538 and 13552; read, not run): more network input and
          policy decisions are owner-formatted kernel-profile values (`RawPacketView`,
          `NetworkAuthority`, `udpIcmpErrorClass` and `EthernetFrameView`, NET-085
          to NET-089), while the IPC completion-port, ring-poll, service-transaction,
          channel-call and active-service-call storage now uses pinned or otherwise
          explicitly memory-safe storage. IM-049 restores the x64 and rv64 kernel
          heap link after IM-044's tagging composition: on an architecture without
          memory tagging the heap's tag platform is two faulting entries constructed
          only under a runtime condition the architecture never sets, so the indirect
          call sites have bounded targets without inventing tag behaviour. These are
          profile and memory-safety hygiene evidence; they do not show the full
          `TarwinNet` module or the linked kernel composing the IPC paths. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "14468-14481")

        DocMarkdown(#"""
        Folded at 13072 (the changes of 12948 and 13035; read, the image not
          built here), §8.1 rules 2 and 3. The whole-link general-register check
          is no longer aarch64-only: `tessera/build/tarwin-kernel/build-kernel.sh:416`
          to `:418` invokes the architecture package's own
          `check-image-general-registers.sh` for the target being linked. The x64
          exception dispatch is now named as a kernel-profile root by
          `tarwin-arch-x64/Sources/TarwinArchX64Asm/kernel-profile.annotations`,
          and the composition's `_cdecl` function carries the matching
          `@_semantics("tarwin.context.any")`
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:420`
          to `:422`). This closes the x64 half of the root gap recorded at 9247.
          **Gaps that stand:** rv64 still has no `kernel-profile.annotations`
          file and `tarwin_rv64_exception_dispatch` no context semantics
          (`ArchRv64.swift:647`); the pending-file list, the image's missing
          strict-memory-safety flags and the unobserved diagnostic counts stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "14483-14497")

        DocMarkdown(#"""
        §8.1 rule 1 (`TARWIN-K0003`): `kcore/Sources/KernelProfileCheck/UnsafeCheck.swift`
          refuses an `unsafe` expression with no `// Invariant:` comment on it, its
          statement or an enclosing block up to the function. kcore is compiled with
          strict memory safety, so every unsafe construct in it is written `unsafe`,
          and `kcore/tests/check-kernel-profile.sh` holds all of them to the rule.
          `tarwin-arch-aarch64`, `tarwin-arch-x64`, `tarwin-arch-rv64` and
          `tarwin-time` are each held to the same rule by
          their own `tests/check-kernel-profile.sh`, as are `tarwin-sync`,
          `tarwin-object` and `tarwin-syscall` (decisions SY-019, SY-020, OC-003,
          EX-131). Since 2913 `tarwin-mm` is held to it too
          (`tarwin-mm/tests/check-kernel-profile.sh`, decision MM-199: record
          storage is reached through the checked `RecordTable` and `RecordCell`
          of `tarwin-mm/Sources/TarwinMM/RecordTable.swift`, so the remaining
          `unsafe` sites are the initializers taking storage, raw page and heap
          bytes and pointers passed through). Run here at 2973: it
          passes ("TarwinMM kernel profile holds"). To do: the other kernel packages are not
          yet compiled with strict memory safety, so their unsafe constructs are not
          yet written `unsafe`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "14498-14515")

        DocMarkdown(#"""
        §8.1 rule 2: save and restore brackets exist per architecture
          (`tarwin-arch-{aarch64,x64,rv64}/Sources/*/KernelFloatingPoint.swift`);
          the stage-0 objects are built for general registers only
          (`tessera/build/tarwin-stage0/kernel-object.sh:9`). The kernel profile check
          (`kcore/Sources/KernelProfileCheck/ContextCheck.swift`, `floatingPointDiagnostics`)
          refuses a floating-point or vector type in a function not marked
          `@_semantics("tarwin.floatingpoint")` (decision KC-020); kcore passes it.
          The same gates also check the machine code (decision KC-023): kcore and
          `tarwin-arch-aarch64`, compiled as kernel objects (`-Xcc -mgeneral-regs-only`),
          name no floating-point or vector register in any instruction and carry no
          unwind tables (rule 4); a fixture compiled without the restriction is
          refused (`kcore/tests/check-kernel-profile.sh`).
          `tarwin-arch-x64/tests/check-kernel-profile.sh` does the same for x64
          objects (no SSE or MMX, no red zone: no x87, MMX, SSE, AVX or mask register
          and no store below the stack pointer, decision AX-046) and
          `tarwin-arch-rv64/tests/check-kernel-profile.sh` for rv64 objects
          (`rv64imac`, integer calling convention, decision AR-050).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "14516-14532")

        DocMarkdown(#"""
        **Gap, §8.1 rule 2** ("Everything else is compiled for general-purpose
          registers only, so no other kernel code can touch floating-point or
          vector state"), found at 3778: the gates above compile each package
          their own way, and the linked kernel is not compiled that way.
          `tessera/build/tarwin-kernel/build-kernel.sh` passes aarch64 modules
          `-Xcc -mbranch-protection=bti` and `-Xcc -mstrict-align` and x64 modules
          `-Xcc -fcf-protection=branch` (lines 43, 178 and 53), with no
          `-mgeneral-regs-only` and no `-mno-sse`, where the stage-0 objects have
          both (`tessera/build/tarwin-stage0/kernel-object.sh:9`, `:10`). Built
          here at 3778 (`build-kernel.sh aarch64`, `TARWIN_KERNEL_PARTIAL=1`,
          `TarwinNet` excluded as in Overall 1): every one of the 45 module
          objects names a floating-point or vector register in some instruction,
          and in the linked image (`tarwin-kernel-aarch64.elf`, 19,060
          instructions) 26 compiled Swift functions do so in 184 instructions,
          outside the entry assembly's own save and restore routines. They are
          ordinary kernel code with no bracket: `exceptionDispatch` clears a
          record with `movi v0.2d` and `stp q0, q0`, `kernelMemoryFill` and
          `kernelMemoryCopy`, `panicSequence`, `takePages` (a population count
          through `cnt v0.8b`), the boot table installer and the ChaCha stream.
          None is marked `@_semantics("tarwin.floatingpoint")`; the compiler
          chose the registers, which is what the rule's second sentence forbids.
          The image boots because nothing yet runs a user thread whose state
          these would overwrite, and the aarch64 exception entry
          (`tarwin_vector_common`) stores q0 to q31 on every exception, which is
          not the lazy save of §12.10 either. The x64 image was not disassembled
          here; its flags are as stated. rv64 Swift modules are compiled
          `rv64imac`, which has no floating-point registers.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "14533-14559")

        DocMarkdown(#"""
        §8.1 rule 3 (`TARWIN-K0001`): contexts are declared with
          `@_semantics("tarwin.context.any")` and `@_semantics("tarwin.context.sleepable")`
          (decision KC-020) and checked on the compiler's SIL by `tarwin-kernel-check`
          (`kcore/Sources/KernelProfileCheck/ContextCheck.swift`): direct calls,
          closures, protocol requirements and their witnesses, class methods, function
          values, C and assembly symbols, and construction of
          `KernelAllocationContext.sleepable` (decisions KC-021, KC-022). Every kcore
          function declares its context and `kcore/tests/check-kernel-profile.sh` proves
          each refusal on a fixture and holds kcore to the rule;
          `tarwin-arch-aarch64/tests/check-kernel-profile.sh` holds the aarch64
          package, compiled for Embedded aarch64 together with kcore, to it (assembly
          routines state their context on their Swift declaration, decision AR-044).
          `tarwin-arch-x64/tests/check-kernel-profile.sh` and
          `tarwin-arch-rv64/tests/check-kernel-profile.sh` hold the x64 and rv64
          packages to it the same way, each compiled for its Embedded target
          together with kcore (decisions AX-046, AR-050).
          `tarwin-time/tests/check-kernel-profile.sh` holds the time package to rules
          1 to 5 as compiled for each of the three ISAs (decision TS-103).
          `tarwin-sync/tests/check-kernel-profile.sh` holds `TarwinSync` to rules 1
          to 5 the same way, compiled with strict memory safety (decision SY-019).
          `tarwin-object/tests/check-kernel-profile.sh` does the same for
          `TarwinObject` (decision OC-003).
          `TarwinSyncObjects` is held by the `tarwin-sync` script (decision SY-020),
          and `tarwin-syscall/tests/check-kernel-profile.sh` holds `TarwinABI`,
          `TarwinSyscall` and the three provider modules (decision EX-131); its
          `channel-calls` and `first-entry` packages are not yet run through it.
          `tarwin-sched/tests/check-kernel-profile.sh` holds `TarwinSched`, compiled
          for each of the three ISAs with the `TarwinTime` functions it calls.
          To do: the other kernel packages (`tarwin-mm`, `tarwin-boot`,
          `tarwin-ipc`, `tarwin-loader`, `tarwin-security`, `tarwin-device`,
          `tarwin-block`, `tarwin-net`, `tarwin-gpu`, `tarwin-power`, `trfs`,
          `tarwin-hv`, `tarwin-probe`, `tarwin-trace`, `tarwin-image`,
          `tarwin-update`, `tarwin-task`) declare no contexts
          (no `tarwin.context` attribute in any of their sources at 2501) and are
          not run through `tarwin-kernel-check`. `tarwin-net/check-kernel-profile.sh`
          is a different gate with the same name: it compiles the converted files
          with `-no-allocations` (NET-036) and checks no context, `unsafe` or
          floating-point rule.
          Rechecked at 2501: `tarwin-panic/tests/check-kernel-profile.sh` holds
          `TarwinPanic` and `TarwinPanicEntry` to rules 1 to 5, compiled with
          `-strict-memory-safety` for each of the three ISAs (`:41`), so the
          package is no longer in the list above. Eleven packages have a script
          of that name (kcore, the three architecture packages, `tarwin-time`,
          `tarwin-sched`, `tarwin-sync`, `tarwin-object`, `tarwin-syscall`,
          `tarwin-panic`, and `tarwin-net`'s compile gate).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "14560-14604")

        DocMarkdown(#"""
        §8.1 rule 5 and §8.3 ("The build computes the maximum stack depth of every
          path from the call graph and fails if any exceeds 80% of its stack
          (`TARWIN-K0002`)"): the analysis is `kcore/Sources/KCore/StackAnalysis.swift:11`.
          Each architecture's `tarwin-stack-depth-*` tool builds its input from the
          linked image (decisions AA-041, AX-040, AR-043). On aarch64
          `tarwin-arch-aarch64/tests/check-stack-depth.sh` holds an image of compiled
          Swift to the budget: the live-translation probe, which is the architecture
          package and kcore as Embedded Swift kernel objects linked in the upper half
          with the entry assembly (decision AA-045).
          `tarwin-arch-x64/tests/check-stack-depth.sh` does the same for x64 with its
          live-translation probe image (decision AX-047).
          `tarwin-arch-rv64/tests/check-stack-depth.sh` does it for rv64 the same
          way (decision AR-051).
          Recursion through a call cycle is accepted only when every function of
          the cycle states an `activations` bound, and is charged each frame times
          its bound (decision KC-026). The aarch64 tool resolves symbol aliases and
          proves compiler jump tables from the image (decision AA-051), so it reads
          the linked aarch64 kernel: on an image linked without the modules that
          fail the kernel-profile compile it needs the entry assembly's annotations
          plus one fact only the composition knows, `calls
          tarwin_aarch64_thread_entry <first thread entry> tarwin_kernel_thread_exit`.
          At 2583 the aarch64 kernel build does this (decision AA-052):
          `tessera/build/tarwin-kernel/build-kernel.sh` runs the tool on the link
          with the entry assembly's annotations and
          `tessera/build/tarwin-kernel/stack-depth-aarch64.annotations`, and the
          build fails on `TARWIN-K0002`. Rebuilt here with
          `TARWIN_KERNEL_PARTIAL=1` (`TarwinHV`, `TarwinHVCalls` and `TarwinNet`
          excluded): 2,960 of 32,768 bytes, deepest from the physical entry, 241
          functions. Gap: the x64 and rv64 kernel builds are not checked and say
          so; `tarwin-stack-depth-x64` on the linked x64 kernel refuses indirect
          jumps in compiled Swift (compiler jump tables it does not prove). The
          figure is of an image that idled after its established stage; the image
          of 2604 idles after its memory stage and **fails this check** when
          rebuilt: `KernelAddressLayout.insertNode`
          (`tarwin-mm/Sources/TarwinMM/KernelAddressSpace.swift:133`) recurses
          with no `activations` bound, so `build-kernel.sh aarch64` stops on
          `TARWIN-K0002` and no depth figure exists for it (Overall 1). The
          check does what §8.3 asks of it; the composition has not been made to
          pass. (It passes since 2746, MM-198: rebuilt in round 17 at 2750 to
          2781, 3,248 of 32,768 bytes, deepest from `tarwin_aarch64_thread_entry`,
          289 functions, `TarwinNet` alone excluded; Overall 1.) Code the link
          discards is not measured. `build-kernel.sh` does not run
          `tarwin-kernel-check`, so rules 1 and 3 hold in the image only for the
          packages their own scripts hold to them.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "14605-14648")

        DocMarkdown(#"""
        §8.2: `kcore` has the listed pieces (`kcore/Sources/KCore/`: intrusive
          lists, trees, locks, atomics, per-CPU, checked arithmetic, allocator).
          "Only the Embedded Swift core library is linked into the kernel": the
          memory routines that library and compiled Swift call (`memcpy`, `memmove`,
          `memset`, `memcmp`, `bcmp`) are the kernel's own on aarch64,
          `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Memory.S` (decision
          AR-045), run on QEMU with alignment checking on by
          `tarwin-arch-aarch64/tests/MemoryRoutinesProbe/run.sh`; x64 and rv64 have
          the same five in `tarwin-arch-x64/Sources/TarwinArchX64Asm/Memory.S`
          (decision AX-044) and `tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Memory.S`
          (decision AR-047), each run on QEMU by its package's
          `tests/MemoryRoutinesProbe/run.sh`. The linked kernel uses them since
          AA-057: `tessera/build/tarwin-kernel/build-kernel.sh` assembles and links
          the architecture's `Memory.S` and the composition's Swift copies are
          gone. Run for this
          request: the aarch64 image builds, passes its stack-depth check and
          `boot-check.sh aarch64` reaches the memory stage with 0 exceptions; the
          rv64 and x64 images link with the five routines defined once (their
          stack-depth check fails on `tarwin-panic` and `tarwin-trace` symbols the
          composition's annotation files for those two architectures do not
          cover, none of them a memory routine; rv64 reports the same 13 errors
          built without this change). To do: the stage-0 build, the
          conformance guest and three probes still carry their own Swift copies
          instead of linking these.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "14649-14672")

        DocMarkdown(#"""
        §8.3 sizes, at 2532: thread stacks of 32 KiB on aarch64 and 24 KiB on
          x64 and rv64, each checked with the guard page below it and shadow-stack
          storage beside it
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelThreadStack.swift:14`,
          `tarwin-arch-x64/Sources/TarwinArchX64/KernelThreadStack.swift:11`,
          `tarwin-arch-rv64/Sources/TarwinArchRv64/KernelThreadStack.swift:12`);
          per-CPU exception stacks of the same size (`ExceptionStack.swift:11` on
          aarch64, `:12` on x64).
          At 2533 the hosted machine models both kinds of shadow stack
          (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ShadowStack.swift`,
          decision AH-024): a kernel one of one eighth of the kernel stack between
          two guard pages, held by one context at a time, and user ones as pages
          ordinary stores cannot write (§11.3 rule 2); a wrong return address is
          the shadow-stack exception, running off an end is the page fault at the
          guard. Host code itself is not protected by one, and the port reports the
          feature absent. Tested by
          `tarwin-arch-hosted/Tests/TarwinArchHostedMachineTests/ShadowStackTests.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "14673-14689")

        DocMarkdown(#"""
        §8.4: per-CPU base `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/Entry.S:65`
          (`TPIDR_EL1`); on x64 the kernel `GS` base, exchanged by `swapgs` at entry
          (`tarwin-arch-x64/Sources/TarwinArchX64Asm/Entry.S:370`, `:1247`); on rv64
          `tp` exchanged with `sscratch` at entry
          (`tarwin-arch-rv64/Sources/TarwinArchRv64Asm/Entry.S:359`, `:365`);
          `kcore/Sources/KCore/PerCPU.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "14690-14695")

        DocMarkdown(#"""
        §8.1 recounted at 2532: the packages whose sources declare contexts are
          kcore, the three architecture packages, `tarwin-time`, `tarwin-sched`,
          `tarwin-sync`, `tarwin-object`, `tarwin-syscall` and `tarwin-panic`, as at
          2501; the seventeen others still declare none. `tarwin-power` has four
          scripts named `check-*-profile.sh` (calls, devices, energy, policy); like
          `tarwin-net`'s they compile the module for the three ISAs with
          `-no-allocations` and run no `tarwin-kernel-check`, so they prove that the
          module compiles as Embedded Swift without implicit allocation (§8.2),
          not rules 1 to 3 of §8.1.
          `tessera/build/tarwin-kernel/build-kernel.sh` still runs neither
          `tarwin-kernel-check` nor a `tarwin-stack-depth-*` tool.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "14696-14706")

        DocMarkdown(#"""
        §8.3 at 2902 (decision AX-052, not rebuilt here): the x64 and rv64
          kernel builds now run the stack-depth step too.
          `tessera/build/tarwin-kernel/stack-depth-x64.annotations` and
          `stack-depth-rv64.annotations` exist, which is what turns the step of
          `build-kernel.sh` on (`:223`; without the file it prints "stack depth
          NOT CHECKED", `:236`), against 80% of the 24 KiB stack; the rv64 tool
          proves compiler jump tables from the image
          (`tarwin-arch-rv64/Sources/TarwinStackDepthRv64/JumpTable.swift`), and
          the x64 kernel is compiled without jump tables, so its tool still
          refuses any indirect jump in compiled code. This closes the gap "the
          x64 and rv64 kernel builds are not checked" recorded above at 2583, as
          far as the files show; the two images were not relinked for this
          entry. The Overall 3 phrase "stack-depth checks ... are not run on the
          linked image" is out of date for all three architectures. The two
          recursive AVL inserts of `TarwinMM` are admitted with a stated limit
          of 96 activations, which is a bound the annotation states and the
          tool does not prove.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "14708-14724")

        DocMarkdown(#"""
        Re-read at 5156, clause by clause, caller by caller. The aarch64
          kernel image was rebuilt here (`build-kernel.sh aarch64`,
          `TARWIN_KERNEL_PARTIAL=1`; `TarwinNet` alone is excluded, as before)
          and disassembled; it was not booted, since `boot-check.sh` needs QEMU
          10.1 and this machine has 6.2. No `check-kernel-profile.sh` was run in
          this round. What the entries above record still holds where this entry
          does not say otherwise:
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "14726-14732")

        DocMarkdown(#"""
        §8.1 rule 2 ("Floating-point and vector types appear only in
            functions marked `@KernelFloatingPoint`, which bracket their use
            with the scheduler's lazy state save"). **Gap:** the rule has a
            checker and no subject. No source of any package marks a function
            `@_semantics("tarwin.floatingpoint")`: the string occurs in the
            checker (`kcore/Sources/KernelProfileCheck/ContextCheck.swift:17`)
            and in its fixture and test only. The three ports' brackets,
            `saveArmKernelFloatingPointState` and
            `restoreArmKernelFloatingPointState`
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelFloatingPoint.swift:33`,
            `:47`), `saveX64KernelFloatingPointState` and its restore
            (`tarwin-arch-x64/Sources/TarwinArchX64/KernelFloatingPoint.swift:32`,
            `:45`) and `saveRv64KernelFloatingPointState` and its restore
            (`tarwin-arch-rv64/Sources/TarwinArchRv64/KernelFloatingPoint.swift:48`,
            `:62`), are named by no source but the file that defines them, test
            sources included. The scheduler's side of the bracket,
            `enterKernelFloatingPoint` and `leaveKernelFloatingPoint`
            (`tarwin-sched/Sources/TarwinSched/SchedulerHeart.swift:220`,
            `:243`), is called by the scheduler's tests and the conformance
            guest (`conformance/guest/Sources/GuestCases/Scheduling.swift:772`
            to `:807`, `PreemptionBound.swift:222`), which count depths and save
            no register; the hosted machine brackets its own model
            (`tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ThreadFrames.swift:507`,
            `:516`). So no kernel function uses floating point under a bracket,
            and nothing joins the scheduler's bracket to a port's.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "14733-14757")

        DocMarkdown(#"""
        §8.1 rule 2, second sentence: **the gap of 3778 stands, smaller.**
            `build-kernel.sh` still gives aarch64 modules `-Xcc
            -mbranch-protection=bti` and `-Xcc -mstrict-align` (`:43`, `:175`)
            and x64 modules `-Xcc -fcf-protection=branch` (`:53`), with no
            `-mgeneral-regs-only` and no `-mno-sse`; rv64 modules are
            `rv64imac_zicfilp1p0` (`:62`). In the image built here
            (`tarwin-kernel-aarch64.elf`, 18,488 instructions) a search of the
            disassembly for the register names `v`, `q`, `d`, `s`, `b` and `h`
            0 to 31 finds 195 instructions in 21 functions. Six are the entry
            assembly's own (`tarwin_vector_common`,
            `tarwin_aarch64_context_switch_common`, `tarwin_aarch64_fp_save`,
            `tarwin_aarch64_fp_restore`, `tarwin_aarch64_eret_frame`,
            `tarwin_aarch64_cpu_suspend`, 125 instructions); the other 15 are
            compiled Swift, 70 instructions (26 functions and 184 instructions
            at 3778): the memory-map carve of `TarwinMM` (`forEachUsableLeaf`),
            `processorFeatures`, `admitOwnPlacement`, `exceptionDispatch`,
            `establishPanicPath` and `establishMemory` of the composition,
            `panicSequence` and the record writer of `TarwinPanicEntry`,
            `PanicState.run`, `KernelImageMap.extents` and three specializations of
            `KernelBootTables` functions in `TarwinImage`, `takePages`, and the ChaCha
            stream's `fill`. None is marked for floating point. The x64 image
            was not built here.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "14758-14779")

        DocMarkdown(#"""
        §8.1 rule 3. The modules that declare contexts were recounted.
            Beside the ten packages of 2532, these now carry
            `@_semantics("tarwin.context…")`: `TarwinIPCKernel` (12 files of
            `tarwin-ipc/kernel`), `TarwinDeviceKernel` (10 files of
            `tarwin-device/kernel`), `TRFSKernel` (7 files of `trfs/kernel`),
            `TarwinGPUKernel` and `TarwinGPUDonation` (5 files of `tarwin-gpu`),
            `TarwinPowerKernel` (`power-kernel/Sources/TarwinPowerKernel/PowerSlab.swift`),
            `TarwinMM` (`RecordTable.swift`) and `TarwinMMPorts` (two files of
            `tarwin-mm/ports`). **Gap narrowed, not closed:**
            `tarwin-kernel-check` is no longer run on `TarwinMM` alone.
            `tarwin-gpu/gpu-kernel/check-embedded.sh` and
            `tarwin-gpu/gpu-donation/check-embedded.sh` build it and hold
            `TarwinGPUKernel` and `TarwinGPUDonation` to strict memory safety,
            context and recursion discipline, stated unsafe invariants,
            allocation-free object builds, rejection of unwind tables and
            rejection of floating-point/vector registers in the object on every
            target.
            `TarwinMM` and the core modules of the pre-existing profile
            scripts keep their earlier coverage. Of the native kernel
            packages named here, `tarwin-ipc/kernel`, `tarwin-device/kernel`,
            `trfs/kernel`, `tarwin-power/power-kernel`,
            `tarwin-loader/loader-kernel` and `tarwin-security/security-kernel`
            still have compile-only `check-embedded.sh` scripts which check no
            context (so does `tarwin-mm/ports/check-embedded.sh` for
            `TarwinMMPorts`): the declarations of those modules are stated
            and unchecked, so an `@AnyContext` function of theirs that calls a
            sleepable one is refused by nothing. The packages with no context declaration in any
            source are now `tarwin-boot`, `tarwin-loader`, `tarwin-security`,
            `tarwin-block`, `tarwin-net`, `tarwin-hv`, `tarwin-probe`,
            `tarwin-trace`, `tarwin-image`, `tarwin-update` and `tarwin-task`,
            and the core modules of `tarwin-ipc`, `tarwin-device`, `tarwin-gpu`,
            `tarwin-power` and `trfs`. `tarwin-device`, `tarwin-gpu` and
            `tarwin-hv` each have a `check-profile.sh`, and `tarwin-power` two
            more (`check-acpi-profile.sh`, `check-firmware-profile.sh`), of the
            same compile-only kind as those of 2532.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "14780-14814")

        DocMarkdown(#"""
        §8.1 rule 1. The "To do" of the first item is narrower: strict
            memory safety is now on in the manifests of the three architecture
            packages, `tarwin-time`, `tarwin-sched`, `tarwin-sync`,
            `tarwin-object`, `tarwin-syscall` with its `providers`, `arch-copy`
            and `wait-donation`, `tarwin-panic/faults` and `record`, and the
            native kernel packages `tarwin-ipc/kernel`, `tarwin-device/kernel`,
            `trfs/kernel`, `tarwin-gpu/gpu-kernel` and `gpu-donation` and
            `tarwin-power/power-kernel`, and in the scripts of kcore,
            `tarwin-mm`, `tarwin-mm/ports` and `tarwin-security/ports`. The
            `// Invariant:` rule (`TARWIN-K0003`) is checked only where
            `tarwin-kernel-check` runs (above), so the native kernel packages
            whose scripts do not run it write `unsafe` and are not held to the
            comment. **Unchanged:**
            `build-kernel.sh` compiles the image's modules without
            `-strict-memory-safety` (its flags are at `:89`) and runs no
            `tarwin-kernel-check`, so in the linked kernel rules 1 and 3 hold
            for the modules their own package's script holds to them and for no
            other.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "14815-14832")

        DocMarkdown(#"""
        §8.1 rule 4 ("the kernel is built without unwind tables"): the
            link discards them. `tessera/build/tarwin-kernel/kernel.ld:101`
            drops `.eh_frame` and `.eh_frame_hdr`, and the image built here has
            no `.eh_frame`, `.debug_frame` or exception-table section. `build-kernel.sh` passes
            the compiler no flag about the tables; the object gates of KC-023 check that for kcore
            and the architecture packages as they compile them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "14833-14838")

        DocMarkdown(#"""
        §8.1 rule 5 and §8.3, the check: run here on the aarch64 link, it
            passes, "stack depth 3344 of 32768 bytes, deepest from
            tarwin_aarch64_thread_entry; 349 functions, 467 call edges" (3,248
            bytes and 289 functions at 2781). The step is at
            `build-kernel.sh:256`. The x64 and rv64 images were not relinked;
            section 34 has their state at 4862 (refused by this check).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "14839-14844")

        DocMarkdown(#"""
        §8.3 ("a shadow stack ... beside it"), in the linked kernel. The
            memory stage places the first thread's stack and the boot
            processor's exception stack as `KernelStackExtent`s, each a guard
            page, the data stack of the architecture's size and one page of
            shadow-stack storage
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:325`,
            `:328`; `tarwin-mm/Sources/TarwinMM/KernelStacks.swift:53`), and
            maps the data stacks only: the shadow storage "stays unmapped ...
            until the architecture's supervisor shadow stack is enabled over it"
            (`MemoryStage.swift:315`). **Gap:** nothing enables one over it. The
            x64 composition makes its contexts with `shadowToken: 0` ("Shadow
            stacks are not enabled in the boot window", `ArchX64.swift:119`) and
            `x64ActivateSupervisorShadowStack`
            (`tarwin-arch-x64/Sources/TarwinArchX64/ArchitecturalPrimitives.swift:327`)
            has no caller; on aarch64 `armWriteGCSControl` (`:407` of that
            package's `ArchitecturalPrimitives.swift`) has no caller, so no
            source turns GCS on for the kernel; the aarch64 and rv64 contexts
            are given the storage the link reserves in the image
            (`__tarwin_boot_shadow_stack`, 16 KiB, `kernel.ld:78`), which rv64
            divides into a trap lane and two thread lanes (`ArchRv64.swift:79`)
            and keeps using after the first thread moves to its placed stack
            (`Bootstrap.swift:268`). So the placed stack of the one thread the
            kernel runs has no shadow stack beside it on any architecture, and
            on rv64 the one in use is shared storage in the image with no guard.
            No kernel thread other than the first exists, so "Each thread" has
            one subject.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "14845-14870")

        DocMarkdown(#"""
        §8.4 ("Per-CPU variables are declared through `kcore`'s per-CPU
            storage type, which places them in the per-CPU block"). **Gap:**
            kcore has the types and nothing declares a variable through them.
            `PerCPUVariable` (`kcore/Sources/KCore/PerCPU.swift:5`),
            `PerCPUVariableOffset` and `PerCPUSectionLayout`
            (`PerCPULayout.swift:6`, `:47`) are named by no source outside kcore
            and its tests; the layout's own comment calls it "the exact
            architecture-independent boundary until that attribute is generated
            by the compiler". What the per-CPU block of the linked kernel holds
            is each architecture package's table of fixed word offsets
            (`ArmPerCPUExceptionLayout`, `X64PerCPULayout`, `Rv64PerCPULayout`),
            written by the composition (`ArchAarch64.swift:150` to `:156`,
            `ArchX64.swift:161`, `ArchRv64.swift:105`) into three pages mapped
            for the boot processor (`MemoryStage.swift:55`, `:336`). The base
            registers are as the entry of 2180 records. The page allocator's
            per-CPU state, the one other per-CPU structure the image has, is
            `PerCPUBuddySet` in the memory stage's own storage
            (`MemoryStage.swift:32`), indexed by processor and not in the
            block.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "14871-14889")

        DocMarkdown(#"""
        §8.2: unchanged. The link takes the composition's objects, the
            architecture's `Entry.S` and `Memory.S` and `Platform.S`, with
            `--no-undefined` and no library (`build-kernel.sh:243` to `:247`),
            so nothing but compiled Embedded Swift and the kernel's assembly is
            in the image.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "14890-14894")

        DocMarkdown(#"""
        §8.3 ("a shadow stack ... beside it"), changed at 5274 (read at 5284).
          The 5156 re-read said the placed stacks' shadow-stack storage is
          mapped by nothing. Since the scheduler stage it is mapped, as ordinary
          writable data: the first thread's at
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:354`
          and each created thread's in `createKernelThread`
          (`Scheduler.swift:133`, the second `mapFreshFrames`, `:151`). The README
          states the consequence itself: "Each kernel stack has its shadow-stack
          storage mapped as plain data: supervisor shadow stacks (GCS, CET,
          Zicfiss) are not enabled over it" (`README.md:96`). **The gap stands
          and has a second half:** the storage is now reachable by an ordinary
          kernel write, which a shadow stack's page protection exists to
          prevent; the x64 contexts are still made with `shadowToken: 0`
          (`ArchX64.swift:123`, `:126`, `:234`). The eight kernel threads of the
          stage are each one entry (`threadEntry`), so the stack-depth
          annotations charge every thread the same deepest path (IM-032);
          IM-032 also compiles rv64 without jump tables and ends x64 calls that
          do not return with a trap so the check can decide the image. The
          check was not rerun here.
          Since 6044 (read at 6045; the image was not rebuilt and the check not
          rerun here) the rv64 kernel is compiled with `-trap-unreachable` too
          (`tessera/build/tarwin-kernel/build-kernel.sh:70`, as x64 at `:56`), so
          on rv64 as well a function that ends in a call that does not return
          is not read as running into the one placed after it; the row of
          IM-032 says "On x64 and rv64". aarch64 has no such flag in the script.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "14895-14919")

        DocMarkdown(#"""
        **Gap, new at 6700 (§8.1 rule 2; §1.4 rule 2):** `TarwinHV` no longer
          compiles in the kernel profile. Since HV-030 (the change of 6466)
          `tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift` builds two
          option sets from array literals (`:26`, `all`; `:50`, the empty set
          of `host`), and with `-O -no-allocations` the compiler refuses both
          ("cannot use allocating type
          '_ContiguousArrayStorage<X64GuestFeatures>' in -no-allocations
          mode"). Seen here at 6700 in the conformance guest's build for
          aarch64, which compiles each kernel module with the kernel's flags
          first (`conformance/guest/build.sh:208`) and, when that fails,
          compiles it over the guest's heap and names it (`:213`, `:274`). So
          HV-027's statement and the gate that keeps it
          (`tarwin-hv/check-profile.sh`, which uses the same flags) no longer
          hold, the kernel image build, which lists `TarwinHV`
          (`tessera/build/tarwin-kernel/build-kernel.sh:144`), stops there
          unless `TARWIN_KERNEL_PARTIAL=1` excludes it, and
          `tessera/build/tarwin-kernel/README.md:90` ("`TarwinNet` is the one
          left") is out of date. The file is compiled for every target, not
          only x64, so the three images are affected alike. Not seen here for x64 and rv64:
          `check-profile.sh` was started and gave no verdict (the workspace's
          file system went away under it).
          The repair is the hypervisor owner's: the two sets written from raw
          values (`X64GuestFeatures(rawValue:)`), which allocate nothing.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "14921-14943")

        DocMarkdown(#"""
        Folded at 7069 (AA-061, the change of 6790; read, and the aarch64
          image built here at 7069 with `TARWIN_KERNEL_PARTIAL=1`), §8.1
          rule 2 ("Everything else is compiled for general-purpose registers
          only"). **The gap of 3778 is closed for aarch64 and narrowed for
          x64.**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "14945-14949")

        DocMarkdown(#"""
        `tessera/build/tarwin-kernel/build-kernel.sh` now forwards
            `-Xcc -mgeneral-regs-only` to every aarch64 module (`:46`) and
            `-Xcc -mno-sse -Xcc -mno-sse2 -Xcc -mno-mmx -Xcc -mno-red-zone` to
            every x64 module (`:60`); rv64 modules stay `rv64imac_zicfilp1p0`
            (`:74`), an ISA string with no floating-point or vector extension.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "14950-14954")

        DocMarkdown(#"""
        On aarch64 the build then reads the link
            (`:295`, `tarwin-arch-aarch64/tests/check-image-general-registers.sh`):
            an instruction that names a `v`, `q`, `d`, `s`, `h`, `b`, `z`,
            `p`, `za` or `zt` register, FPCR or FPSR fails the build unless
            its function is one of the eleven entry routines of
            `tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/floating-point.symbols`,
            and a listed routine that names none fails too.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "14955-14961")

        DocMarkdown(#"""
        Built here: the gate printed "general-purpose registers only
            outside 11 floating-point routine(s)". Counted independently from
            the disassembly of `tarwin-kernel-aarch64.elf` (431 functions) with
            the gate's own pattern: 325 instructions name such a register, all
            in those eleven routines (`tarwin_aarch64_sve_save` 51,
            `tarwin_aarch64_sve_restore` 50, the two streaming routines 48
            each, `tarwin_vector_common` and
            `tarwin_aarch64_context_switch_common` 36 each,
            `tarwin_aarch64_fp_save`, `tarwin_aarch64_fp_restore` and
            `tarwin_aarch64_eret_frame` 18 each, the two ZA routines one
            each); no compiled Swift function does (15 functions and 70
            instructions at the last count above). The stack-depth check of
            the same build passed ("stack depth 3392 of 32768 bytes").
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "14962-14974")

        DocMarkdown(#"""
        **Gaps that stand.** The x64 link has no such gate: AA-061 says so
            itself ("The x64 image has no equivalent gate yet; the flags alone
            hold it"), and the x64 image was not built here. rv64 has none
            either; its ISA string is what holds it. No function of the
            composition is marked for floating point, so the first sentence of
            rule 2 (a bracket around every use) still has no subject in the
            image, as the entries above record.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "14975-14981")

        DocMarkdown(#"""
        The image is still partial. The build excluded `TarwinHV`,
            `TarwinHVCalls` and `TarwinNet`
            (`tarwin-kernel-aarch64.excluded`): the gap of 6700 above stands
            (`tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift:26` still
            builds `all` from an array literal), and `TarwinHVCalls` now falls
            with the module it imports, which the 6700 entry did not name.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "14982-14987")

        DocMarkdown(#"""
        Folded at 8396 (AX-058 and AR-066, the change of 8324; read, the
          images not built here), §8.1 rule 2 ("Everything else is compiled
          for general-purpose registers only"). **The gap of 7069 ("The x64
          link has no such gate … rv64 has none either") is closed.**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "14988-14991")

        DocMarkdown(#"""
        `tessera/build/tarwin-kernel/build-kernel.sh:294` now runs the
            architecture's own `tests/check-image-general-registers.sh` on
            every link, not on aarch64 alone.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "14992-14994")

        DocMarkdown(#"""
        x64 (`tarwin-arch-x64/tests/check-image-general-registers.sh`):
            an instruction naming an `xmm`, `ymm`, `zmm`, `mm`, `st`, `k` or
            `tmm` register, an x87 instruction, LDMXCSR or STMXCSR, or one of
            the XSAVE, FXSAVE or AMX-configuration families fails the build
            outside the eight entry routines of
            `tarwin-arch-x64/Sources/TarwinArchX64Asm/floating-point.symbols`,
            and a listed routine that has none fails too. The two symbols of
            the application-processor trampoline that are 16-bit and 32-bit
            code (`legacy-mode.symbols`) are read in their own mode, with no
            exemption.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "14995-15004")

        DocMarkdown(#"""
        rv64 (`tarwin-arch-rv64/tests/check-image-general-registers.sh`):
            an instruction naming an `f` or `v` register, `fcsr`, `frm`,
            `fflags`, `vstart`, `vxsat`, `vxrm` or `vcsr`, or a `vset*`
            instruction fails the build outside the five routines of
            `tarwin-arch-rv64/Sources/TarwinArchRv64Asm/floating-point.symbols`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "15005-15009")

        DocMarkdown(#"""
        Each package's `tests/check-kernel-profile.sh` proves both
            refusals on assembled fixtures (x64 `:117` to `:206`, rv64 `:121`
            on). Not run here, and neither image was rebuilt, so that the
            gate passes on today's x64 and rv64 links is the change's
            statement, not this audit's.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "15010-15014")

        DocMarkdown(#"""
        **Gap that stands:** no function of any composition is marked for
            floating point, so the first sentence of rule 2 (a bracket around
            every use) still has no subject in an image.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "44")
            .docAttribute("audit-node-source-lines", "15015-15017")

        DocMarkdown(#"""
        Folded at 7069 (AA-060 with KC-027, the change of 6720; read, tests
          not run), §8.4 ("Per-CPU variables are declared through `kcore`'s
          per-CPU storage type, which places them in the per-CPU block").
          The gap above ("kcore has the types and nothing declares a variable
          through them") is **narrowed in the aarch64 package and stands in
          the image.**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "45")
            .docAttribute("audit-node-source-lines", "15018-15023")

        DocMarkdown(#"""
        `ArmPerCPUControl`
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/PerCPUBlock.swift:11`)
            is the seven words the entry assembly reads through the per-CPU
            base, as one variable placed first in an `ArmPerCPUSection`
            (`:53`), which is a `PerCPUSectionLayout` of kcore; the section
            cannot be made if the variable is not at offset 0 with the
            assembly's size. Another package declares its variables with
            `declare(_:)` (`:79`); `initializeBlock(base:control:)` (`:123`)
            writes the control words and zeroes the rest; the running CPU's
            instance is `armPerCPUVariable(_:in:)` (`:152`, through TPIDR_EL1)
            and a named CPU's is `slot(_:forCPU:firstBlock:)` (`:104`).
            `tests/IPIProbe/run.sh` runs two QEMU CPUs on blocks made this way
            (not run here).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "46")
            .docAttribute("audit-node-source-lines", "15024-15036")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside `tarwin-arch-aarch64` and
            kcore names `ArmPerCPUSection`, `ArmPerCPUControl`,
            `PerCPUVariableOffset` or `PerCPUSectionLayout` (searched in every
            package's sources and in `tessera/build/tarwin-kernel`). The
            composition still writes the block as raw words at
            `ArmPerCPUExceptionLayout` offsets
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:150`
            to `:156`), so the linked aarch64 kernel declares no per-CPU
            variable through kcore's type, and no kernel package declares one
            of its own. x64 and rv64 have no counterpart: their blocks are
            still `X64PerCPULayout` and `Rv64PerCPULayout` word tables
            (`ArchX64.swift:161`, `ArchRv64.swift:105`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "47")
            .docAttribute("audit-node-source-lines", "15037-15048")

        DocMarkdown(#"""
        Folded at 7266 (AX-057 and AR-065, the change of 7253; read, tests
          and probes not run), §8.4 ("Per-CPU variables are declared through
          `kcore`'s per-CPU storage type, which places them in the per-CPU
          block"). The last sentence of the entry above ("x64 and rv64 have no
          counterpart") is **superseded in the two packages and stands in the
          images.**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "48")
            .docAttribute("audit-node-source-lines", "15050-15055")

        DocMarkdown(#"""
        x64: `X64PerCPUControl`
            (`tarwin-arch-x64/Sources/TarwinArchX64/PerCPUBlock.swift:10`) is
            the words the entry assembly reads through the GS base, as one
            variable placed first in an `X64PerCPUSection` (`:59`); `declare`
            `:85`, `slot(_:forCPU:firstBlock:)` `:110`, `initializeBlock`
            `:129`, `x64InstallPerCPUBase(_:section:)` `:157`,
            `x64PerCPUVariable(_:in:)` `:173`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "49")
            .docAttribute("audit-node-source-lines", "15056-15062")

        DocMarkdown(#"""
        rv64: `RvPerCPUControl`
            (`tarwin-arch-rv64/Sources/TarwinArchRv64/PerCPUBlock.swift:10`),
            read through `tp` and, from user mode, `sscratch`, first in an
            `RvPerCPUSection` (`:64`); `declare` `:89`, `slot` `:114`,
            `initializeBlock` `:133`, `rvPerCPUVariable(_:in:)` `:169`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "50")
            .docAttribute("audit-node-source-lines", "15063-15067")

        DocMarkdown(#"""
        Evidence in each package: four tests of `PerCPUBlockTests.swift`
            (the Swift layout against the assembly source and the word
            layout; one instance per CPU; the same words as the word
            initializer; refused blocks), and `tests/IPIProbe/run.sh`, which
            the registry has as `probe.x64.ipi` and `probe.rv64.ipi`
            (`conformance/Sources/HostSuites/Registry.swift:943`, `:899`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "51")
            .docAttribute("audit-node-source-lines", "15068-15073")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside the two packages names
            `X64PerCPUSection`, `X64PerCPUControl`, `RvPerCPUSection` or
            `RvPerCPUControl` (searched in every package's sources and in
            `tessera/build/tarwin-kernel`). The compositions still build
            their blocks with the word initializers the decisions keep for
            them: `initializeX64PerCPUControlBlock` and
            `x64InstallPerCPUBase(_:bytes:)`
            (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:160`,
            `:193`), `initializeRv64PerCPUControlBlock` (`ArchRv64.swift:104`),
            and raw words on aarch64 (`ArchAarch64.swift:150` to `:156`). So
            on the three architectures the type §8.4 requires exists beside
            the entry assembly's words, no linked kernel declares a per-CPU
            variable through it, and no kernel package outside the
            architecture packages declares one of its own.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "52")
            .docAttribute("audit-node-source-lines", "15074-15087")

        DocMarkdown(#"""
        §8.3 ("a shadow stack (... aarch64 GCS when present ...) beside it";
          "Interrupts and exceptions run on per-CPU stacks of the same size"),
          the architecture half on aarch64, added at 7897 (decision AA-062).
          `tarwin-arch-aarch64` can now run the kernel on guarded control
          stacks: `ArmKernelShadowStacks.admitted`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelShadowStack.swift:40`)
          admits them when FEAT_GCS is machine-wide and the root uses the
          guarded (FEAT_S1PIE) layout; `armKernelShadowStackPage`
          (`StageOne.swift:296`) is the leaf an ordinary store cannot write,
          mapped by `ArmKernelTranslation.insertShadowStack` and
          `protectShadowStack` (`UserTranslation.swift:679`, `:692`); the
          checked initializer (`KernelShadowStack.swift:62`) proves a thread's
          and a CPU's exception extent against the root, each with a guard
          page below; `enter` (`:135`, `tarwin_aarch64_gcs_enter`,
          `Sources/TarwinArchAarch64Asm/Entry.S:3076`) turns return checking
          on for the CPU; the exception entry moves to the per-CPU exception
          shadow stack at the first level and returns to the interrupted one,
          and thread work runs on the thread's. Tests:
          `tests/TarwinArchAarch64Tests/KernelShadowStackTests.swift` and
          `tests/KernelShadowStackProbe/run.sh`, which passed here on a QEMU
          11.1.3 `max` CPU (store to the page faults before and after the
          enable; a forged return is taken without GCS and raises the GCS
          exception with it; two threads switch on their own shadow stacks; an
          exception and one nested in it run on the exception shadow stack)
          and reports NOT RUN on an emulator whose CPU has no FEAT_GCS (the
          PATH's 6.2.0 here), failing instead when `TARWIN_REQUIRE_GCS=1`.
          So `armWriteGCSControl` "has no caller" in the entry above is no
          longer the whole state on aarch64: the package has the path.
          **The gap that stands** is in the linked kernel, outside this
          package: `tessera/build/tarwin-kernel` builds its aarch64 root with
          `layout: .direct` and no optional feature
          (`Sources/TarwinKernel/ArchAarch64.swift:78`), under which no
          shadow-stack leaf exists, maps the placed stacks' shadow storage as
          plain data and never calls `enter`; its per-CPU block leaves the
          gate word zero (`ArchAarch64.swift:152`), so the entry path behaves
          as before. The probe is not in the conformance registry, and the
          registry's emulator was not checked for FEAT_GCS here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "53")
            .docAttribute("audit-node-source-lines", "15089-15125")

        DocMarkdown(#"""
        Folded at 8572 (AA-063, the change of 8430; read, the probe run
          here and passed), §8.1 rule 2 ("functions marked
          `@KernelFloatingPoint`, which bracket their use with the scheduler's
          lazy state save (section 12.10)") with §12.10 rule 2 ("safe under
          nesting and interrupted kernel execution; kernel floating-point
          state must never leak into a user frame").
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "54")
            .docAttribute("audit-node-source-lines", "15127-15132")

        DocMarkdown(#"""
        aarch64 now has the architecture half of the bracket:
            `ArmKernelFloatingPointLane`
            (`tarwin-arch-aarch64/Sources/TarwinArchAarch64/KernelFloatingPoint.swift:37`),
            a per-thread run of 528-byte, 16-aligned frames, one for each
            depth. `enter(depth:)` (`:100`) saves the registers it finds into
            the frame of that depth and gives the kernel code zeroed control
            and status words (`tarwin_aarch64_fp_kernel_defaults`,
            `Entry.S:596`); `leave(depth:)` (`:117`) puts the frame back.
            Both run with the architected exceptions masked, so an interrupt
            that itself enters the bracket nests at the next depth instead of
            tearing a save. The routine is one of the twelve of
            `floating-point.symbols`, the list the general-registers gate
            allows.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "55")
            .docAttribute("audit-node-source-lines", "15133-15145")

        DocMarkdown(#"""
        Run here: `tests/KernelFloatingPointProbe/run.sh` (QEMU, EL1),
            which is entry "probe.aarch64.kernel-floating-point" of the
            host-suite registry
            (`conformance/Sources/HostSuites/Registry.swift:995`, related case
            `sched.kernel-floating-point`). It passed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "56")
            .docAttribute("audit-node-source-lines", "15146-15150")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside the package's tests and
            probe names the lane: no aarch64 `SchedulerMachine` forwards
            `saveUserFPForKernel` and `restoreUserFPForKernel` to it, so
            `SchedulerHeart.enterKernelFloatingPoint` (section 12) still
            reaches it in no composition. The depth the lane is made for is
            the caller's; the scheduler's bound is
            `maximumKernelFloatingPointDepth`, 8
            (`tarwin-sched/Sources/TarwinSched/SchedulerHeart.swift:267`), and
            nothing ties the two. x64 and rv64 have no lane. And as before, no
            function of any composition is marked for floating point, so the
            bracket has no subject in an image. It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "57")
            .docAttribute("audit-node-source-lines", "15151-15161")

        DocMarkdown(#"""
        Folded at 9032 (IM-036, the change of 8870, and the change of 8999;
          read), §8.3 ("The build computes the maximum stack depth of every
          path from the call graph and fails if any exceeds 80% of its stack")
          and §8.1 rule 2.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "58")
            .docAttribute("audit-node-source-lines", "15163-15166")

        DocMarkdown(#"""
        IM-036: the stack-depth check reads a function whose last
            instruction is its call of `__stack_chk_fail` as continuing into
            the function placed next; when that was the stack-guard entry,
            each such function of the panic path closed a cycle through the
            panic and no bound existed. The link now places
            `tarwin_stack_check_failed` and the function it calls directly
            after the entry assembly (`tessera/build/tarwin-kernel/kernel.ld`),
            and rv64 modules are compiled with `-riscv-min-jump-table-entries`
            at its maximum, because a function optimized for size ignores
            `-max-jump-table-size=0` and a jump table is an indirect jump with
            no landing pad (§25.2, "Forward-edge integrity", Zicfilp). This is a property of the check's reading
            of fall-through, removed by placement rather than by an
            annotation; the check itself is the architecture packages'.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "59")
            .docAttribute("audit-node-source-lines", "15167-15179")

        DocMarkdown(#"""
        8999: `X64GuestFeatures` no longer builds an option set from an
            array literal (`tarwin-hv/Sources/TarwinHV/X64GuestFeatures.swift`
            has no `[.` literal left), which is the cause the gap of 6700
            names for `TarwinHV` leaving the kernel profile. The composition's
            README now lists `TarwinNet` as the one module that does not
            compile with `-no-allocations`
            (`tessera/build/tarwin-kernel/README.md`, "What is not composed
            yet"). **Not confirmed here** that the gap of 6700 is closed: no
            image was built this round (the header says why), so the
            paragraph of 6700 is not withdrawn, only its named cause.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "60")
            .docAttribute("audit-node-source-lines", "15180-15189")

        DocMarkdown(#"""
        Folded at 9247 (KC-028, the change of 9200; read, the image not
          built here), §8.1 rules 1 and 3 and §8.3. `build-kernel.sh` now
          runs `tarwin-kernel-check` over every module of the image together
          (`tessera/build/tarwin-kernel/build-kernel.sh:247`, step `PROFILE`):
          each module is lowered again with `-emit-silgen` and the check is
          given all of them, so a callee in another package is seen. The
          function the aarch64 vector enters is named as a root by
          `entry tarwin_aarch64_exception_dispatch`
          (`tarwin-arch-aarch64/Sources/TarwinArchAarch64Asm/kernel-profile.annotations`)
          and must declare `@AnyContext`
          (`kcore/Sources/KernelProfileCheck/ContextCheck.swift:343` to `:365`;
          the composition's function is
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchAarch64.swift:375`);
          an entry no module defines is refused. A diagnostic fails the build
          unless its file is listed in
          `tessera/build/tarwin-kernel/kernel-profile.pending`. This
          supersedes "`build-kernel.sh` does not run `tarwin-kernel-check`"
          and "runs no `tarwin-kernel-check`" in this section's entries
          above.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "61")
            .docAttribute("audit-node-source-lines", "15190-15208")

        DocMarkdown(#"""
        **Gaps that stand.** (a) `kernel-profile.pending` lists 35 source
            files (9 of `tarwin-device`, 5 of `tarwin-mm`, 4 of `tarwin-ipc`,
            3 each of `tarwin-boot`, `tarwin-net` and the composition, 2 each
            of `tarwin-hv`, `tarwin-loader` and `tarwin-power`, 1 each of
            `tarwin-gpu` and `tarwin-security`) whose diagnostics are counted
            and reported, not refused; among them are the composition's
            callees of the aarch64 exception dispatch, which declare no
            context yet. Rules 1 and 3 therefore hold in the image for every
            file not on the list and for no file on it. (b) Only
            `tarwin-arch-aarch64` has a `kernel-profile.annotations`: the x64
            and rv64 dispatches (`ArchX64.swift:320`, `ArchRv64.swift:191`)
            are named as entries by no file and carry no context attribute,
            so on those two architectures the interrupt path is not a root of
            the check. `kcore/PLATFORM.md` states both. (c) The image's
            modules are still compiled without `-strict-memory-safety` (the
            flag does not occur in `build-kernel.sh`). (d) How many
            diagnostics the pending files carry is printed by a build and was
            not observed here. The status stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "62")
            .docAttribute("audit-node-source-lines", "15209-15226")

        DocMarkdown(#"""
        Folded at 10557 (AX-062 and AR-067, the change of 10444; read, the
          host tests run, the two probes not run: QEMU on this machine is
          6.2), §8.1 rule 2 with §12.10 rule 2, as the entry of 8572 above.
          **"x64 and rv64 have no lane" in that entry no longer holds.**
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "63")
            .docAttribute("audit-node-source-lines", "15228-15231")

        DocMarkdown(#"""
        x64: `X64KernelFloatingPointLane`
            (`tarwin-arch-x64/Sources/TarwinArchX64/KernelFloatingPoint.swift:88`,
            `enter(depth:)` `:166`, `leave(depth:)` `:192`). What a frame
            holds is decided from the XCR0 the kernel runs under
            (`X64KernelFloatingPointState`, `:29`, `init?(xcr0:avx512:)`
            `:51`): 1,024 bytes of components 0 to 2, or with the AVX-512
            components the size CPUID leaf 0xD gives. rv64:
            `Rv64KernelFloatingPointLane`
            (`tarwin-arch-rv64/Sources/TarwinArchRv64/KernelFloatingPoint.swift:55`,
            `frameBytes(vlenb:)` `:67`, `enter` `:144`, `leave` `:161`): f0
            to f31, fcsr, v0 to v31 and the vector control registers. Both
            give the kernel code default control state after the save
            (`tarwin_x64_fp_kernel_defaults`, `Entry.S:946`;
            `tarwin_rv64_fp_kernel_defaults`, `Entry.S:919`), each listed in
            its package's `floating-point.symbols`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "64")
            .docAttribute("audit-node-source-lines", "15232-15246")

        DocMarkdown(#"""
        Not in the specification, chosen by AX-062 and AR-067 (and by
            AA-063 before them): the control state kernel floating-point code
            runs under, and that APX registers and AMX tiles are not part of
            an x64 frame. On rv64 the trap entry saves no vector register, so
            a handler's own frame is all that keeps what it interrupted;
            AR-067 reads §12.10 rule 2 as already requiring the bracket
            before the first vector instruction.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "65")
            .docAttribute("audit-node-source-lines", "15247-15253")

        DocMarkdown(#"""
        By the rows' own account, not executed anywhere: the x64 frame
            with AVX-512 ("the wide frame has been executed nowhere yet"),
            and on rv64 the vector half natively (the emulator has no vector
            extension; the probe's machine-mode firmware performs the vector
            instructions against a 128-bit register file).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "66")
            .docAttribute("audit-node-source-lines", "15254-15258")

        DocMarkdown(#"""
        Run here at 10557: `KernelFloatingPoint` of `tarwin-arch-x64` (5
            tests) and of `tarwin-arch-rv64` (4), all passed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "67")
            .docAttribute("audit-node-source-lines", "15259-15260")

        DocMarkdown(#"""
        **Gaps that stand.** No source outside the three packages' tests
            and probes names a lane (searched every package and
            `tessera/build` for the three type names): no `SchedulerMachine`
            of any composition forwards `saveUserFPForKernel` and
            `restoreUserFPForKernel` to one, and no function of any
            composition is marked for floating point. The two new probes
            (`tarwin-arch-x64/tests/KernelFloatingPointProbe/run.sh`,
            `tarwin-arch-rv64/tests/KernelFloatingPointProbe/run.sh`) are in
            no entry of the host-suite registry, which has the aarch64 one
            only (`conformance/Sources/HostSuites/Registry.swift:1014`;
            section 34). It changes no status.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "68")
            .docAttribute("audit-node-source-lines", "15261-15271")

        DocMarkdown(#"""
        Folded at 10557 (AH-073, the change of 10471; read,
          `ExceptionStackTests` run here, 12 passed), §8.3 ("Interrupts and
          exceptions run on per-CPU stacks of the same size"). The hosted
          machine can now be given per-CPU exception stacks
          (`HostedMachine.installExceptionStacks`,
          `tarwin-arch-hosted/Sources/TarwinArchHostedMachine/ExceptionStacks.swift:54`):
          one stack per CPU with a guard page below and, unless declined, a
          shadow stack beside it; the interrupt and exception handlers run
          there, the thread executing for the CPU having moved its own stack
          pointer (`hosted_call_on_stack`, `Sources/CHostedStack/StackSwitch.c`,
          arm64 and x86-64 hosts; refused on another host). A context switch
          on that stack is refused and counted, and work that switches
          threads is asked for with `requestThreadWork()` (`:117`) and run
          on the interrupted thread's stack when the outermost entry returns
          to code that can be preempted, which is the rule of the hardware
          ports (AA-046, AX-049, AR-053).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "69")
            .docAttribute("audit-node-source-lines", "15272-15287")

        DocMarkdown(#"""
        Not in the specification, chosen by AH-073: what a machine whose
            contexts are host threads does for §8.3, that installing the
            stacks is opt-in, and that code interrupted with interrupts
            masked gets no thread work.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "70")
            .docAttribute("audit-node-source-lines", "15288-15291")

        DocMarkdown(#"""
        **What stands.** `installExceptionStacks`, `requestThreadWork`
            and `setThreadWorkHandler` are named by no source outside the
            package (searched every package and `tessera/build`), so no
            hosted composition of the kernel packages handles on these
            stacks; a machine that was not given them "behaves as before".
            The default size is the package's, 512 KiB
            (`HostedKernelStack.defaultMappedBytes`, `KernelStack.swift:30`),
            not the 32 KiB and 24 KiB of §8.3, so a depth that passes on the
            host says nothing of the target's stack. The status
            stays Partial.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "71")
            .docAttribute("audit-node-source-lines", "15292-15301")

        DocMarkdown(#"""
        Read at 10588 (round 66, with section 12.10), §8.1 rule 2
          ("Everything else is compiled for general-purpose registers only").
          **The whole-link check runs on aarch64 only.** The entry of 8396
          above read `build-kernel.sh:294` as running each architecture's
          `tests/check-image-general-registers.sh` "on every link, not on
          aarch64 alone", and AX-058, AR-066 and `TARWIN-CHANGES.md:416` say
          the same. Main at 10588 has
          `if [ "$arch" = aarch64 ]; then … check-image-general-registers.sh`
          (`tessera/build/tarwin-kernel/build-kernel.sh:395` to `:398`), and
          no other line of the build names the script. The two scripts exist
          (`tarwin-arch-x64/tests/check-image-general-registers.sh`,
          `tarwin-arch-rv64/tests/check-image-general-registers.sh`) and each
          package's `check-kernel-profile.sh` still tests them on fixtures;
          the kernel build does not call them. **Gap** (regression of the
          closure of 8396): an x64 or rv64 kernel image is no longer refused
          when a compiled function names a floating-point or vector register;
          the options of `:62` and `:77` are what holds the rule there, as
          before AX-058. Which change narrowed the condition was not found:
          the server answered 502 to every `cairn cat --at` and `cairn log`
          of this round. The repair is the build's owner's: run
          `$tarwin/$archdir/tests/check-image-general-registers.sh` for every
          `$arch`, as the two decisions state.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "72")
            .docAttribute("audit-node-source-lines", "15302-15323")

        DocMarkdown(#"""
        Folded at 12129 (the change of 12018; read, the checker not run),
          §8.1 for the recovery kernel. `tarwin-panic/recovery/check-kernel-profile.sh`
          lowers the recovery program's exact embedded module list once per
          kernel target and runs `tarwin-kernel-check` over the linked whole,
          so context discipline, the floating-point rule, recursion bounds and
          written unsafe invariants are checked across module boundaries. The
          check has a pending list of ten source files outside `tarwin-panic`
          (`recovery/kernel-profile.pending`: eight in `tarwin-boot` and
          `tarwin-mm`, one each in `tarwin-object` and `tarwin-update`) whose
          pre-existing diagnostics are counted and reported but not yet refused;
          a diagnostic anywhere else fails. **Gaps:** the pending files mean the
          profile is not yet enforced whole, the script was not run in this round,
          and no recovery boot image was built. This is checking evidence for the
          recovery composition, not a change to the linked kernel's own profile
          gaps.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "73")
            .docAttribute("audit-node-source-lines", "15325-15339")

        DocMarkdown(#"""
        Folded at 12537 (the changes of 12459, 12526 and 12537; read, the
          embedded scripts not run), §8.1. The audit entry of 12459 above already
          records what that change wrote: `tarwin-gpu/gpu-kernel/check-embedded.sh`
          and `tarwin-gpu/gpu-donation/check-embedded.sh` now run
          `tarwin-kernel-check` over their own modules, compile them with strict
          memory safety and `-no-allocations`, reject unwind tables and reject
          floating-point or vector registers in the aarch64 object; the scripts
          were read here and say so. Two composition facts narrow but do not close
          the surrounding gap: the conformance guest now compiles
          `TarwinSchedKernel` because `TarwinIPCKernel` needs it
          (`conformance/guest/build.sh`), and
          `tarwin-ipc/kernel/check-embedded.sh` now compiles that module too,
          but `TarwinIPCKernel` itself is still only compiled, not passed to
          `tarwin-kernel-check`. **New host evidence:** building the filtered
          `ServiceContextTests` here emitted strict-memory-safety warnings in
          `tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelServiceContext.swift`
          for unmarked unsafe constructs (the tests then passed), so even the
          first half of the profile is not clean there. Checked again at 12537:
          the whole-link general-register check still runs only for aarch64
          (`tessera/build/tarwin-kernel/build-kernel.sh:412` to `:417`); the
          x64 and rv64 regression recorded above stands.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "74")
            .docAttribute("audit-node-source-lines", "15341-15361")

        DocMarkdown(#"""
        Folded at 12584 (AX-065 and the changes of 12540 and 12582; read,
          nothing run), §8.1 rule 2 with §5.1. The x64 CET execution probe is
          now real bare-metal evidence rather than only a host-suite promise:
          `tarwin-arch-x64/tests/ControlFlowProbe/run.sh` boots the real kernel
          entry and vector thunks through the PVH harness, activates supervisor
          shadow-stack and indirect-branch tracking, and checks #CP/ENDBR, a
          valid ENDBR64 target, #CP/NEAR-RET, a shadow-stack page fault for an
          ordinary store and a successful WRSS access; missing CPU features print
          NOT RUN. It is wired as `probe.x64.control-flow`. **Gap:** the probe
          was not run here (QEMU 6.2 and no evidence of CET hardware/KVM), so it
          is target evidence available, not target evidence observed. Separately,
          the change of 12582 extends the GPU kernel/donation floating-point and
          vector-register object checks from aarch64 to x64 and rv64
          (`gpu-kernel/check-embedded.sh`, `gpu-donation/check-embedded.sh`).
          This audit's earlier aarch64-only wording for those package-local
          scripts is therefore out of date; the whole-kernel image check remains
          aarch64-only as recorded above. No composition gap closes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "75")
            .docAttribute("audit-node-source-lines", "15363-15379")

        DocMarkdown(#"""
        Folded at 12654 (the change of 12649; `ServiceContextTests` run here,
          21 passed), §8.1 rule 1. The service kernel now marks the unsafe
          buffer, pointer, precondition and discard accesses in
          `KernelServiceContext.swift` with `unsafe` explicitly. Recompiling that
          file for the filtered test on this machine emitted no StrictMemorySafety
          warning, so the warning recorded at 12537 is closed for this package.
          **Standing:** this is source hygiene in one package's host test build,
          not a completed `tarwin-kernel-check` composition; `TarwinIPCKernel`
          is still not passed to that checker by its embedded gate, and the
          whole-kernel general-register check remains aarch64-only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "76")
            .docAttribute("audit-node-source-lines", "15381-15390")

        DocMarkdown(#"""
        Folded at 13119 (IM-045 to IM-048, the change of 13099; read, no kernel
          image rebuilt or booted), §8.3's per-thread shadow stacks. The kernel
          composition now maps thread shadow storage through a supervisor
          shadow-stack leaf where the architecture's mandatory mechanism has one:
          rv64 uses the Zicfiss write-only leaf
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchRv64.swift:170` to
          `:174`) and x64 uses CET's Write=0/Dirty=1 leaf
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/ArchX64.swift:223` to
          `:231`), while aarch64 keeps ordinary data until machine-wide FEAT_GCS
          evidence selects a guarded-permission layout
          (`ArchAarch64.swift:194` to `:200`). The memory-stage transition passes
          the first thread's dynamic shadow end into `archPrepareThread`
          (`Bootstrap.swift:309` to `:314`); x64 activates supervisor CET in the
          first never-returning frame on that mapped storage (`:327` to `:341`).
          Secondary idle contexts are initialized with their own shadow base and end
          (`Scheduler.swift:581` to `:590`). **Gaps:** this is composition source
          evidence only; no x64 or rv64 image was rebuilt or booted in this round,
          aarch64 GCS remains uncomposed, and the x64 user-entry PL0 token
          publication expressly remains undone. The build-time and target evidence
          gaps of §8 stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "77")
            .docAttribute("audit-node-source-lines", "15392-15411")

        DocMarkdown(#"""
        Folded at 13270 (the change of 13270; read), §8.1 rule 1 hygiene only.
          The two `unsafe names[i]` reads of `moveForLauncher` in
          `tarwin-object/Sources/TarwinObject/HandleTable.swift:575` and `:590`
          now state the invariant that `names` is the caller's kernel-private copy
          read inside its bounds. This is the exact form of evidence rule 1 asks
          every unsafe construct to carry; it changes no behavior and does not
          prove the rest of the object package or kernel image clean. The central
          `kernel-profile.pending` still names many files, and no kernel build was
          run here. Status unchanged.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "78")
            .docAttribute("audit-node-source-lines", "15413-15421")
    }
}
