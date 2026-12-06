import DocKit

/// Specification audit for §7, Images and the loader. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 13729–14382.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§7 Images and the loader — Mechanism", path: "tarwin/spec-audit/foundation/07-images-and-the-loader")
enum SpecAudit07ImagesAndTheLoader {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 13729–14382. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "13729-14382")
            .docAttribute("audit-source-sha256", "4dd843783c10e46fad4f1b61f40ca4df8b76e4418d3a1fc143d4a7cf924a82b5")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 17235 (the change of 17227; read, not run), §7.2 step 3.
          `validateLinkImage` now validates TLS and dispatch operands against the
          same immutable image before any write: a TLS record requires a PT_TLS
          template and an offset inside its memory extent; dispatch candidates
          must be valid tagged local entries with a featureless fallback; slots
          and fields are strictly ordered; and every field names a dispatch slot,
          stays outside TLS and originally carries that set's fallback RVA. This
          closes operand substitution inside the already validated write set, but
          remains host package mechanism rather than a booted process loader. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "13731-13740")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16186; read, not run), §7.1 and §7.5.
          Producer-side image tools now reject a malformed canonical certificate-chain
          JSON envelope before writing a signed artifact, and the kernel linker
          validates note 4 with the same train admission rule the loader applies:
          impossible calendar versions, already expired images, a kernel TIR version
          different from its train and an expiry outside the role window never leave
          the linker. This closes a producer/consumer metadata mismatch; it is not
          booted-loader evidence. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "13742-13749")

        DocMarkdown(#"""
        Folded at 16161 (the changes of 15932, 15934, 16146, 16157 and 16158; read,
          not run), §7.2 and §7.5. tarboot's x64 target admission now uses the complete
          AVX10.2/APX evidence closure of section 5 rather than a partial feature bit.
          Loader-memory composition installs images only through validated linkage, so
          catalog-provided image bytes, linkage validation and process image
          installation are one composable boundary rather than three separately trusted
          steps. Image artifact reproducibility invariants are pinned by tests, and the
          embedded generic probes now cover binding installation and kernel-image trust
          at the freestanding boundary. These are host and embedded-profile mechanisms;
          no booted production loader yet composes the whole chain. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "13751-13760")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15801; read, not run), §7.2 step 3.
          Batch closure resolution now treats dependency order as exact edge
          evidence: the input closure remains strictly module-name ordered,
          duplicate identity is refused before any reservation, a module the
          plan marked already loaded must already be bound, dependencies bind
          before dependents, and each image's imports are resolved in one pass
          (`tarwin-loader/linking/Sources/TarwinLoaderLinking/LinkClosureResolution.swift`).
          Failure before installation withdraws every newly bound closure
          module newest-first, with a final exactly-once sweep, so a partial
          load cannot leave a reusable name or handle behind. Host mechanism
          and tests only; no booted loader composition changed. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "13762-13773")

        DocMarkdown(#"""
        Folded at 15783 (the change of 15718; read, not run), §7.2 step 3.
          LD-159 records the batch closure-resolution contract: in exact
          dependency order, each image's imports resolve once against the
          process module table before that image is bound; an already loaded
          module is reused without rebinding; refusal withdraws the batch's
          reservations newest first; successful handles are indexed so later
          installation rollback withdraws exactly the same bindings; and a
          relocation-free image's empty write set is valid input. In this
          interval the change is documentation only — `TARWIN-CHANGES.md` and
          `docs/decisions.md`, no `tarwin-loader` source — so it narrows the
          design but does not yet implement the step. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "13775-13785")

        DocMarkdown(#"""
        Folded at 15710 (the change of 15699; read, not run), §7.2 step 3.
          Closure validation becomes closure-wide: `LinkClosureValidation`
          plans dependency-first over the whole closure rather than image by
          image, extending the batch resolution of 15601 with the validation
          half of the step
          (`tarwin-loader/linking/Sources/TarwinLoaderLinking/LinkClosureValidation.swift`).
          Package mechanism with host tests; no process creation composes it.
          No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "13788-13795")

        DocMarkdown(#"""
        Folded at 15604 (the change of 15601; read, not run), §7.2 step 3.
          `resolveLinkClosure` is the batch form of import binding for a whole
          dependency-ordered closure: each framework image binds in the order
          `planModuleDependencyOrder` proved, one pass over its import records
          against the modules already bound, so resolution never costs the
          product of images and imports; duplicate module names, missing export
          indices and wrong metadata are closed outcomes, and on every result
          but `.resolved` the call has withdrawn everything it reserved, newest
          first, leaving the module table as it was
          (`tarwin-loader/linking/Sources/TarwinLoaderLinking/LinkClosureResolution.swift:70`).
          Package mechanism with host tests
          (`Tests/TarwinLoaderLinkingTests/LinkClosureResolutionTests.swift`);
          no process creation composes it. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "13797-13809")

        DocMarkdown(#"""
        Folded at 15365 (the changes of 15298 and 15300; read, not run),
          §7.2 and §7.5. `validateLinkImage` now ties loader records back to the
          same admitted immutable file, proves the complete relocation write set
          disjoint, inside the reservation and inside complete file-backed RW data,
          and returns a `LinkValidatedImage` value without which the binding
          wrappers cannot be called (`tarwin-loader/linking/Sources/TarwinLoaderLinking/LinkageValidation.swift:29`
          to `:56`, `:82` to `:130`). Kernel image linking now treats `.eh_frame`
          and `.eh_frame_hdr` as foreign sections for role `kernel` while keeping
          them valid for other boot-set roles (`tarwin-image/Sources/TarwinImageLink/KernelImageLinker.swift`;
          IM-057). Both remain package mechanisms; no process creation or linked
          kernel boot evidence composes the validated-linkage wrapper yet. No
          status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "13811-13822")

        DocMarkdown(#"""
        Folded at 15319 (the change of 15272; read, not run), §7.4 with
          §25.3. `SealedCodeIndex` measures a frozen compile-service Code object
          once into a caller-pinned BLAKE3 tree, emits only the sibling witnesses
          of the page being faulted, and `sealedCodeFramePageIn` hashes the
          private frame itself on every page-in before `SealedCodeObject` may
          publish it; a wrong-position or tampered frame invalidates the object
          rather than publishing (`tarwin-loader/Sources/TarwinLoader/SealedCodeIndex.swift:1`
          to `:36`, `:88` to `:180`, `:225` to `:245`). This directly supplies the
          measurement/verification mechanism §7.4 requires for native compile-service
          code. Nothing outside tarwin-loader's own tests references it at this
          sequence, so the memory manager still has no production frozen-object
          read callback or sealed-page-in composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "13825-13836")

        DocMarkdown(#"""
        Folded at 15225 (the change of 15198, LD-156; read, not run), §7.2
          eager binding. `TarwinLoaderLinking.planModuleDependencyOrder` extracts
          dependency edges directly from `.tirload` import records of an admitted
          image closure, binary-searches strictly sorted module names, canonicalizes
          and deduplicates edges in caller-pinned storage, refuses missing modules
          and cycles, and emits dependency-before-dependent eager order
          (`tarwin-loader/linking/Sources/TarwinLoaderLinking/ModuleDependencyPlan.swift:125`
          to `:150`, `:211` to `:253`). It answers the graph producer the loader
          previously lacked, including a cost benchmark, but nothing outside its
          tests calls it (`grep` at this sequence), so no process creation or
          image-loading composition uses the order yet. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "13839-13849")

        DocMarkdown(#"""
        Folded at 14593 (the change of 14558, IM-053; the focused linker test
          run here, 1 passed), §7.5. `tarwin-image-link` now admits a relative
          relocation target only inside the page-granularity memory extent of a
          load, or exactly at the image end for linker boundary symbols
          (`tarwin-image/Sources/TarwinImageLink/KernelImageLinker.swift:368` to
          `:377`). The unmapped ELF-header page and alignment gaps between
          protection classes are refused; the test of
          `KernelImageLinkTests.swift:223` to `:240` covers both and the admitted
          end boundary. This tightens the kernel-image conversion contract. It is
          still host-side image-link evidence: the audit did not rebuild or boot a
          kernel image here, and section 6 records an independent current type
          error in the aarch64 kernel composition. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "13852-13863")

        DocMarkdown(#"""
        Folded at 13729 (the change of 13709, LD-149; read, not run), §7.2 step
          3's late-loaded static-TLS initialization. `ProcessLateTLS` now reads the
          relocated template from the process's written copy-on-write image data
          after binding, never from zeroed staging, validates layout, template,
          alignment, control-block and destination overlap in pinned ordinal
          storage, and writes each existing thread's block only in bounded chunks
          through a `LateTLSUserWriter`. The installer invokes it after final
          protections and before publishing the staged `StaticTLSLayout`; failure
          unloads the image, unplaces it, reports `threadInitialization` and leaves
          the layout unpublished. This is production-form loader-memory machinery,
          but still hosted/package evidence rather than a linked kernel with a
          thread registry and user-copy port. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "13865-13876")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13351; read, not run):
          `testAnEntryOutsideExecutablePagesUndoesTheWholeLaunch` in
          `tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageProcessLaunchTests.swift`
          proves the section 11.2/7.2 rollback shape after a late entry refusal:
          an image whose entry is in data leaves no live process or image, no
          writable-data execution mapping, no extra pages and no staging bytes, and
          the same storage and process slot then accept a correctly admitted image.
          This is host-package evidence only; no linked kernel performs image
          admission or process launch. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "13878-13886")

        DocMarkdown(#"""
        Folded at 13072 (the change of 13072; read, not run), the evidence side
          of §7.2 and §34.1's Loader and code-signing suite. Every signed-image
          loader case now owes one strict completion row in a
          `tarwin-loader-health` prefix (`conformance/Sources/Acceptance/LoaderBehaviorHealth.swift`):
          image integrity, page integrity, expiry/revocation, train target and
          trust state. The collector accepts `completed-passed`, turns
          `completed-failed` and `failed-incomplete` into failure, and treats an
          incomplete, missing, duplicate or malformed behavior row as unverified
          through the shared checker (`BehaviorHealth.swift`). **Standing:** this
          is stricter evidence accounting, not new loader machinery and not an
          observed target pass.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "13888-13898")

        DocMarkdown(#"""
        §7.1, read at 2456: the profile is checked when an image is inspected.
          Page size per machine `tarwin-loader/Sources/TarwinLoader/Image.swift:7`;
          a `PT_LOAD` that is misaligned, carries a flag other than R, W and X, or
          is both writable and executable is refused (`Image.swift:68`), as is one
          that shares a protection page with the segment before it (`LoadOrder`);
          `PT_DYNAMIC` and `PT_INTERP` are refused (`Image.swift:121`). The seven
          note types are captured once each, a repeat being an error
          (`ELF64.swift:13`); sections `ELFSections.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "13899-13906")

        DocMarkdown(#"""
        §7.2 step 2: CPU features `TargetSupport.swift:114` (`TVISA-RT-0004`);
          `svec` mode `SVecAdmission.swift:18` (`TVISA-RT-0002`). Step 4: trap-site
          and unwind tables are validated by `ImageExceptionTables.swift:525`;
          registration with a process is `ImageLoadRegistration.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "13907-13910")

        DocMarkdown(#"""
        §7.2 step 1: train, expiry and signature admission
          `tarwin-loader/Sources/TarwinLoader/TrainAdmission.swift:68`; revocation and
          the 182-day developer limit `RevocationAdmission.swift:35`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "13911-13913")

        DocMarkdown(#"""
        §7.2, §34.1 "Loader and code signing" on target:
          `tarwin-loader/tests/LoaderExecutionProbe/run.sh` links the freestanding
          loader and security modules into a bare-metal guest for each ISA and runs
          admission of a signed image, its refusals (altered content, altered
          signatures, unpinned root, expired, revoked, wrong train, wrong target),
          page-in verification with tampering after load, and both relocation kinds
          (on aarch64 through `pacia`). Each guest judges a signed image of its own
          machine: aarch64 uses the interoperability boot-set image, while x64 and
          rv64 use `probe-fixture` output written only after the kernel loader
          admits it under a probe-only root (`tests/LoaderExecutionProbe/README.md:17`
          to `:28`). The x64 and rv64 signer is therefore not independent of the
          loader project, and the kernel paths that would call these entry points
          at process creation are not part of the probe.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "13914-13926")

        DocMarkdown(#"""
        §7.2 step 3: RIDL link check `RIDLBinding.swift:123`; initializer order
          `ImageInitializers.swift:3`; sharing `ImageSharingCache.swift:9`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "13927-13928")

        DocMarkdown(#"""
        §7.3: dispatch selection and GPU entries
          `PlainImageBindingInstallation.swift:199`, `:330`; system-call range
          `SystemCallRange.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "13929-13931")

        DocMarkdown(#"""
        §7.5, §7.6: placement in 2^18 slots `tarboot/Sources/Tarboot/Placement.swift`
          (`chooseKernelVirtualBase`), drawn from the kernel's own position set
          (`KernelPositions`, decision BO-064; agreement with `TarwinImage` is tested
          by `tarwin-image/tests/TarwinImageLinkTests/KernelPositionAgreementTests.swift`);
          relative relocations `tarboot/Sources/Tarboot/BootLoader/RelativeRelocations.swift:69`;
          independent region slides `tarwin-mm/Sources/TarwinMM/AddressSpace.swift:1471`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "13932-13937")

        DocMarkdown(#"""
        §7.4: compile-service role and sealed Code objects
          `tarwin-security/Sources/TarwinSecurity/CompileService.swift`; page-in of
          sealed pages through the image BLAKE3 tree
          `tarwin-loader/Sources/TarwinLoader/SealedCodePaging.swift` (policy and
          object state, hosted tests; not yet called by the memory-object or process
          packages).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "13938-13943")

        DocMarkdown(#"""
        Re-read at 2765. §7.1 rule 1 ("Type `ET_DYN`, little-endian, machine
          `EM_AARCH64`, `EM_X86_64` or `EM_RISCV`"): the header check is
          `tarwin-loader/Sources/TarwinLoader/Image.swift:32` (class 64-bit,
          little-endian, kind 3, the machine equal to the target loaded for).
          §7.3 ("The `.tirload` section holds, in order"): the directory reads the
          eight tables in the specification's order
          (`LoaderRecords.swift:8`, `:19`); a ninth, "Dispatch fields", follows
          the feature table only under version 2 of the section
          (`tarwin-loader/IMAGE-WIRE.md:77`), a table §7.3 does not list (it
          carries the field layout TVISA.md gives dispatch sets; recorded here,
          not a deviation of the eight).
          §7.2 ("The loader is part of the kernel. To load an image into a
          process, it"): since 2744 the place a kernel does so is one call,
          `ProcessLaunchMachine.prepareProcess`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift:61`,
          called at `:187`). **Gap, unchanged in substance:** no source but the
          host test machine implements it; the linked kernel compiles
          `TarwinLoader` and uses it for its own placement only
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift:74`,
          `ImageBoundaries.swift:150`), so the five steps have run in sequence
          over one image only in the hosted loader
          (`tarwin-loader/hosted`, used by
          `tessera/build/tarwin-hosted/Sources/TarwindKernel/LaunchImage.swift`),
          the W1 bootstrap (`tessera/build/tarwin/Sources/TarwinW1Bootstrap/ProcessImages.swift`)
          and the execution probe above.
          Since LD-127 the part of `prepareProcess` that is the loader's and the
          protected data's is written once for a native kernel, allocation-free:
          `tarwin-loader/loader-kernel/Sources/TarwinLoaderKernel/ImageInstance.swift`
          (`makeExecutable`, `codePageFault`, `unloadInstance`, `prepareProcess`,
          `discardProcess`) over the memory-manager boundary `ImageInstanceMemory`;
          tests `tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageInstanceTests.swift`.
          Since LD-134 that boundary has its conformer over the memory manager:
          `tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageInstanceMapping.swift`
          (`ImageInstanceMapping`, `populateImageCode`; one sealed `Code` object
          per instance, every page proved on its way in, shared by the processes
          that load it), tested over `TarwinMM`'s own object space and address
          spaces in
          `tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageInstanceMappingTests.swift`.
          Since LD-135 the data half is there too:
          `tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageInstanceData.swift`
          (`ImageInstanceData`: one template object per instance made from the
          authenticated file, a copy-on-write clone of it per process, the
          loader's writes through a staging buffer with only changed pages
          written back), tests
          `tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageInstanceDataTests.swift`
          and `ImageInstanceDataBenchmarks.swift` beside it.
          Since LD-136 the two halves and the protected record are used in one
          order by one function, with the undo of a load that stops part-way:
          `tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageInstanceLoad.swift`
          (`KernelProtectedData.loadProcess`, `unloadProcess`; the first process
          names and marks the instance, a later one shares its record and code),
          tests `ImageInstanceLoadTests.swift` and `ImageInstanceLoadBenchmarks.swift`
          in the same test directory. The binding installers have in-place forms
          for the staging buffer (`bindPlainImageInPlace`,
          `tarwin-loader/Sources/TarwinLoader/PlainImageBindingInstallation.swift`;
          `bindArmImageInPlace`, `ArmImageBindingInstallation.swift`); each is
          tested against its full installer in
          `tarwin-loader/tests/TarwinLoaderTests/PlainImageBindingInstallationTests.swift`
          and `ArmImageBindingInstallationTests.swift`.
          No kernel composition supplies its `ImageMemoryMachine` or
          `ImageDataMachine` (storage read, translation revocation, object
          destruction) or calls these yet: the linked kernel stops before process
          creation. `loadProcess` is tested with a relative rebase as the
          loader's writes. The binding installers run inside it through
          `KernelProtectedData.loadBoundProcess`, and an executable's launch
          (plan, load, binding, entry check, entitlement record) is
          `launchExecutable`, undone by `endLaunchedProcess`
          (`tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/ImageProcessLaunch.swift`,
          decision LD-137; binders `ArmImageBinder` over `bindArmImageInPlace`
          and `PlainImageBinder` over `bindPlainImageInPlace`). Tests
          `ImageProcessLaunchTests.swift` and `ImageProcessLaunchBenchmarks.swift`
          in the same test directory run the aarch64 binder over a signed image
          with loader records (relative and authenticated relocations, a feature
          byte, empty trap and unwind tables); `PlainImageBinder` compiles for
          all three targets but no hosted test runs it (the hosted world is
          aarch64), and the `planMismatch` and `noEntry` outcomes have no test
          (no admitted image reaches them).
          (Read against the source at 3564 and stands: the five functions are at
          `ImageInstance.swift:82`, `:113`, `:154`, `:189` and `:206`; the
          sources naming `ImageInstanceMemory` were then that file and its test,
          and since LD-134 also `TarwinLoaderMemory`; tests not run.)
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "13944-14024")

        DocMarkdown(#"""
        Gaps: §7.4: no kernel path creates a `SealedCodeObject` or assigns the
          role yet; the hosted loader still carries its own sealed-code model
          (`HostedImageCache.entry` in
          `tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/Loader.swift`),
          though with `HostedImageLoader(space:cache:codeSigning:)` the bytes it
          seals are the ones protected page-in prepared (LD-124).
          §7.6 ("The direct
          map, the allocator's regions and the per-CPU areas are randomized
          separately at startup"; also §13.14): the linked kernel draws four
          startup ranges (direct map, allocator, per-CPU, kernel stacks), each from
          its own draws of a ChaCha stream keyed from the boot seed
          (`tarwin-image/Sources/TarwinImage/KernelStartupRandomization.swift:90`
          `KernelStartupLayout`, called from
          `tessera/build/tarwin-kernel/Sources/TarwinKernel/Bootstrap.swift`
          `bootstrapAtVirtualBase`, IM-014) and maps the direct map at its drawn
          base. Until 2604 only the direct map was mapped. Since the memory stage
          of 2604 (IM-017, IM-018) the drawn kernel-stacks and per-CPU ranges are
          used: the first thread's stack and the boot processor's exception stack
          are installed at the drawn base of the kernel-stacks range and its
          control block at the drawn base of the per-CPU range
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel/MemoryStage.swift:308`),
          and `tarwin-mm`'s `KernelAddressLayout` is given the four drawn ranges
          and the image (`MemoryStage.swift:228`). Gap: the allocator range is
          still a reservation, since no kernel heap is started in it (§14).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "14025-14048")

        DocMarkdown(#"""
        Re-read at 5653, clause by clause, caller by caller. A caller is a
          source outside `tarwin-loader/Sources/TarwinLoader` that is not a
          test, a fuzz target or a benchmark.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "14049-14051")

        DocMarkdown(#"""
        §7.1 rules 1 to 3 stand as cited above. Rule 2 ("`PT_GNU_RELRO`
            covers relocated read-only data; `PT_TLS` holds the TLS template"):
            `ImageRelroCursor.swift:19`, `ImageRelroSealPlan.swift:26`,
            `TLSTemplate.swift:49`. Rule 4 ("The sections are those of TVISA.md
            section 18.2"): `validSectionInventory`
            (`tarwin-loader/Sources/TarwinLoader/ELFSections.swift:52`) refuses a
            section whose name is not one of 25 (`tesseraSectionBit`, `:20`).
            Twenty are the names of TVISA.md §18.2; the other five are
            `.tirload`, `.note.tessera`, `.dynsym`, `.dynstr` and `.tirinit`
            (LD-046, LD-060, LD-098). The rule now names `.tirload` (TW-047);
            the other four are open question 35. The order §18.2 gives the
            sections is not checked by this function.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "14052-14063")

        DocMarkdown(#"""
        §7.1, the notes. Note 1 ("BLAKE3-256 of the image without its
            signature"): `nativeSigningID` (`HybridEnvelope.swift:1`) hashes the
            file with the build identifier zeroed and the two signatures left
            out; the certificate chain is inside the hash. Note 2 ("over the
            build identifier, the train, the CPU target and the entitlements"):
            `nativeSigningMessage` (`HybridEnvelope.swift:56`) writes a domain
            string and exactly those four, the last three with their lengths.
            Note 4: nine bytes, three trains (`TrainAdmission.swift:87`). Note
            6: required when the caller says the image is finalized and refused
            otherwise (`ELF64.swift:170`). Note 7: two bytes, profile and kind.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "14064-14073")

        DocMarkdown(#"""
        §7.2 step 1. `nativeImageExecutionAdmission`
            (`ExecutionAdmission.swift:82`), the one function that makes the
            whole decision of steps 1 and 2 with the codes `TIR-RT-0400` to
            `0402` and `TVISA-RT-0002` and `0004`, has two callers: the
            conformance guest (`conformance/guest/Sources/GuestCases/Loader.swift`)
            and the fixture maker of the execution probe
            (`tarwin-loader/Sources/ProbeFixture/main.swift`). The parts have one
            more: `tarboot`, for the kernel and the boot set
            (`trainNoteIsAdmitted`, `targetFeatureSetIsSupported`,
            `targetSVecIsAdmitted` at
            `tarboot/Sources/Tarboot/KernelPlacement.swift:126`, and
            `BootSetNativeImages.swift`; revocation at
            `tarboot/Sources/Tarboot/Signing/KernelImageAuthentication.swift`).
            **Gap:** no kernel calls any of them for an image it loads into a
            process. The hosted kernel has its own admission
            (`tessera/build/tarwin-hosted/Sources/TarwindSigning/Admission.swift:40`):
            one pinned debug key and no certificate chain or revocation list,
            where `TarwinHosted.md` HS-009 has `tarwind` verify "the
            signature, train, CPU features and entitlements (Tarwin.md section
            7.2)"; and its train check is a comparison of the note's first six bytes with the literals
            `26.11.1` and `26.11.2` and a refusal of an expiry before `26.11.1`
            (`Admission.swift:67`), not `trainNoteAdmission` against a running
            train, so it reports neither `TIR-RT-0400` nor `TIR-RT-0402` and
            will refuse every image of a later train.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "14074-14097")

        DocMarkdown(#"""
        §7.2 step 2: mechanism as cited; callers are those of step 1. The
            hosted kernel compares the target note with the W0 baseline
            (`Admission.swift:70`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "14098-14100")

        DocMarkdown(#"""
        §7.2 step 3, clause by clause.
            "Maps segments with randomized placement (section 13.9)":
            `ImagePlacementSpace` (`ImagePlacement.swift:26`; the window
            `2^32` to `2^43` of Appendix A.2 and the 2^28 positions of §13.9 at
            `:2`, `:3`) is used by `tarwin-loader/w0/Sources/TarwinW0Verify/UserPlacement.swift:61`
            only; the hosted loader draws with its own
            `HostedImagePlacement.choose`
            (`tarwin-loader/hosted/TarwinLoaderHosted/Sources/TarwinLoaderHosted/Placement.swift:23`).
            `loadProcess` takes the base from its caller (`ImageProcessTarget.base`),
            and it has none.
            "binds imports eagerly against the images already loaded or the
            frameworks it loads in turn": `ProcessImageSet.load`
            (`ProcessImageSet.swift`, LD-142) opens each framework a process
            does not hold before the image that imports it, resolves, installs,
            binds and registers it (step 4), refuses a cycle, a missing module
            (`TIR-RT-0200`) and a misnamed one, and on any refusal removes what
            the load installed and closes every image once (tests
            `ProcessImageSetTests`, scale `ProcessImageSetBenchmarkTests`;
            inside the embedded no-allocation gate, which specializes it over
            the installer of `embedded-probes/ProcessImageSetProbe.swift`).
            Its installer over the image cache and the memory manager is
            `ProcessImageMemoryInstaller`
            (`loader-memory/Sources/TarwinLoaderMemory/ProcessImageInstall.swift`,
            LD-143): `open` holds the framework's cache instance, `install`
            places, reserves the TLS block and binds through `loadBoundProcess`
            or `launchExecutable`, and a refusal leaves nothing (tests
            `ProcessImageInstallTests`, scale `ProcessImageInstallBenchmarks`;
            inside the loader-memory embedded check).
            A module name reaches its verified image through `ImageCatalog`
            (`Sources/TarwinLoader/ImageCatalog.swift`, LD-144): each framework
            of the train is judged once by `nativeImageSharedAdmission`, its
            page index and export index built once (`ImageCatalogBuild.swift`),
            and judged again only after the revocation list, trust store,
            developer mode or day changed (tests and scale `ImageCatalogTests`).
            The installer's `ProcessImageProvider` over the catalog is
            `CatalogImageProvider`
            (`loader-memory/Sources/TarwinLoaderMemory/CatalogImageProvider.swift`,
            LD-145): it opens the module in the catalog, judges and builds a
            not yet judged image outside the catalog's lock, waits for another
            load's judgement, pins what the process needs in one block, and
            draws the image's base among the free positions of the image window
            with the kernel's random words (section 13.9); a refusal or a
            shortage leaves nothing pinned, and a shortage records nothing
            against the image (tests `CatalogImageProviderTests`, scale
            `CatalogImageProviderBenchmarks`).
            The judgement itself is `KernelImageTrust`
            (`Sources/TarwinLoader/KernelImageTrust.swift`, LD-146): the trust
            store of section 25.3 (roots matched byte for byte through a hash
            index), the revocation member, the running train, developer mode
            and the clock, with `judgeShared` and `judgeExecutable` taking
            their workspace in one block and answering nil, not a refusal,
            when there is none; every change of that state advances the
            catalog's epoch in the same call, and a judgement overtaken by a
            change is stale (tests and scale `KernelImageTrustTests`, against
            the really signed W1 `tessera.init`; specialized in the loader
            core's embedded check by `embedded-probes/KernelImageTrustProbe.swift`).
            On target the guest case `loader.trust-state`
            (`conformance/guest/Sources/GuestCases/Loader.swift`,
            `conformance/check-loader-guest.sh`, LD-147) runs that state and an
            `ImageCatalog` on the aarch64, x64 and rv64 QEMU machines over the
            signed interop image: the class a root is enrolled as, developer
            mode, the revocation member and the day each decide, and a load
            through the catalog judges once per epoch. The case is a guest
            object, not a kernel that owns the state.
            **Gap:**
            no kernel image conforms to `ImageLoadKernel` or owns a
            `KernelImageTrust`, nothing enrolls the release root from the boot
            handoff and no call installs a revocation member through it; the
            provider gets the catalog's lock, pinned memory, random words, the
            judgement against the trust state and the binder through that
            protocol, so the hosted
            loader still loads the group its caller
            hands it (`Loader.swift:159`, `loadGroup`) and resolves through a
            closure; the provider is generic and the loader-memory embedded
            check compiles it without specializing it.
            `planEagerImageLoadOrder` (`ImageDependencyPlan.swift:80`), which
            orders a group known in advance, has no caller.
            The binding itself is `ImageModuleTable` (`ImageModuleTable.swift`,
            LD-141): a process's modules by name, `ImageImportScan` naming each
            framework still to load and reporting a cycle, and `resolve`
            turning every import record into its address through the module's
            `ImageExportIndex` (`ImageExportIndex.swift`) after the RIDL link
            check, kind and type-tag checks, each refusal `TIR-RT-0200`
            (tests `ImageImportBindingTests`, scale
            `ImageImportBindingBenchmarkTests`; inside the embedded
            no-allocation gate). Its output is the `importAddresses` of
            `PlainImageBinder` and `ArmImageBinder`. **Gap:** the module table
            is owned by `ProcessImageSet`, which no kernel composition holds,
            and none builds an index when it caches an image instance, so
            outside tests the addresses still come from the hosted resolver
            closure.
            Read against its sources at 7431; it stands: outside
            `tarwin-loader`'s two files and `ImageImportBindingTests.swift`
            no source names `ImageModuleTable` or `ImageExportIndex`. Tests
            not run here.
            "fills runtime and dispatch slots and the feature table, signs code
            pointers in storage form with the process's keys (aarch64)": the
            appliers are reached through `bindPlainImageInPlace` and
            `bindArmImageInPlace` only, and those have no caller (the `writes`
            argument of `loadProcess` is where one would be).
            `StoragePointerSigner` (`AuthenticatedRelocations.swift:2`) is
            conformed to by the conformance guest
            (`GuestCases/Loader.swift:31`, the machine's own `pacia`) and the
            execution probe; no source signs with the keys of a process object.
            "lays out static TLS (TVISA.md section 19.2)": `StaticTLSLayout`
            (`StaticTLSLayout.swift:15`), `reserveInitialImageTLS` and
            `reserveLateImageTLS` (`ImageTLSReservation.swift:48`, `:97`),
            `initializeTLSBlock` (`TLSTemplate.swift:86`). The binders take an
            image's reservation, and `ProcessMainThreadArea.make`
            (`loader-memory/Sources/TarwinLoaderMemory/MainThreadArea.swift`,
            LD-140) builds a new process's main-thread control block and
            static TLS area over the memory manager from the layout and the
            process's relocated templates (hosted tests
            `MainThreadAreaTests`, both block directions). **Gap:** no kernel
            composition calls it (no `ProcessLaunchMachine` conformer uses
            the loader), and nothing copies a later image's template into the
            surplus of threads that already exist (TVISA.md section 19.2).
            "and then makes relocated data read-only": `planImageLoadProtections`
            is called by `TarwinLoaderKernel` and `TarwinLoaderMemory`
            (`ImageInstanceLoad.swift`, step 5 of its order), which stand as
            described above.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "14101-14221")

        DocMarkdown(#"""
        §7.2 step 4 ("Registers the image's trap-site table and unwind
            tables with the process"): both installers return an
            `ImageLoadRegistration` (`ImageLoadRegistration.swift:10`: exception
            tables, initializer plan, system-call range, GPU entry count) for
            "the process owner". **Gap:** no source outside the loader reads
            one; `loadProcess` takes a closure that returns `Bool`, so the
            registration its writes produce has nowhere to go, and no process
            object holds trap-site or unwind tables. The hosted loader keeps
            trap addresses for its own rewriting
            (`TarwinLoaderHosted/TrapSites.swift`).
            Since LD-139 the registration has a place:
            `ProcessImageTables`
            (`tarwin-loader/Sources/TarwinLoader/ProcessImageTables.swift`), one
            per process over records the kernel pins, sorted by address.
            `register` keeps what `loadBoundProcess` returns
            (`ImageBoundProcess.registration`) at the image's placement;
            `trapCode(at:)` answers the code of a trap instruction at a program
            counter by two binary searches (`ImageTrapCursor.code(at:)`,
            `ImageExceptionTables.swift`), `unwindTables(containing:)` the
            image's unwind sections at their final addresses, and
            `systemCallRange` the one interval of §10.1; `withdraw` removes an
            image. Tests `ProcessImageTablesTests` (six), benchmark
            `LoaderScaleBenchmarkTests.testTrapSiteLookupIsLogarithmicInImagesAndSites`;
            compiled allocation-free for the three targets by
            `check-loader-core-embedded.sh`. **Gap, narrowed:** no process
            object owns a `ProcessImageTables`, no trap path of a kernel calls
            `trapCode(at:)` to make a `tirTrap` exception
            (`tarwin-task/Sources/TarwinTaskCore/ExceptionRouting.swift:15`), and
            no system-call entry reads `systemCallRange`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "14222-14250")

        DocMarkdown(#"""
        §7.2 step 5 ("Runs initializers in priority order on the process's
            main thread ... or on the loading thread"): `inspectImageInitializers`
            (`ImageInitializers.swift:102`) and `ImageInitializerPlan` (`:40`).
            Across a process's images `ProcessImageSet.nextInitializer(on:)`
            gives them in load order, each image's by priority, and makes a
            caller of the other context wait (LD-142). **Gap:** nothing takes
            a record from it and runs it, in any kernel. §7.3 lists no table for
            initializers; the loader reads them from `.tirinit` (open question
            35).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "14251-14259")

        DocMarkdown(#"""
        §7.2, last paragraph ("the kernel caches verified,
            relocated-read-only-ready images per train"): `ImageInstanceCache`
            (`loader-memory/Sources/TarwinLoaderMemory/ImageInstanceCache.swift:58`,
            decision LD-138) keeps one instance (`ImageInstanceStorage`) per
            running train and build identifier, indexed by `ImageSharingCache`
            (`ImageSharingCache.swift:50`, key `ImageSharingKey`,
            `ImageSharing.swift:9`). `acquire` (`:115`) finds or makes the
            instance and reserves the load's attachment; its hold carries the
            storage and train word `loadProcess`, `loadBoundProcess` and
            `launchExecutable` take; `release` (`:151`) gives the hold back and
            evicts the instance with its last one. Tests
            `ImageInstanceCacheTests` (two processes share one instance's code
            pages and record; another image or train is another instance; last
            unload evicts; refused load leaves nothing; full cache and full
            table refuse), benchmark `ImageInstanceCacheBenchmarks`. **Gap:**
            no kernel composition owns a cache and calls it from
            `ProcessLaunchMachine.prepareProcess`; hosted tests are its only
            caller. An image is cached while a load holds it and not after
            (LD-138), so a train's images are verified again once no process
            has them.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "14260-14279")

        DocMarkdown(#"""
        §7.3: stands as cited. The system-call range cited there
            (`SystemCallRange.swift`) is §10.1's, not a table of §7.3; it is
            computed inside the installers and returned in the registration of
            step 4, so it has no reader either.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "14280-14283")

        DocMarkdown(#"""
        §7.4 ("Only the loader, the hypervisor ... and memory objects
            sealed by the compile service ... produce executable mappings"): the
            rule a mapping is checked by is `permitsMapping`
            (`tarwin-mm/Sources/TarwinMM/Mapping.swift:40`): execute only with
            read, only on a sealed code object, never with write. The gap
            stands: `CompileServiceRole`, `SealedCodeObject` and
            `sealedCodePageIn` are named by no source outside
            `tarwin-security/Sources/TarwinSecurity/CompileService.swift` and
            `SealedCodePaging.swift`.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "14284-14292")

        DocMarkdown(#"""
        §7.5 ("with no relocations other than relative relocations applied
            by `tarboot`"): `tarboot` refuses a kernel image whose loader
            records hold anything but the relative table
            (`tarboot/Sources/Tarboot/BootLoader/TargetValidation.swift:99`,
            called at `KernelImageInstallation.swift:53`), and the image linker
            produces none (IM-001). Present, and run at every boot of the
            composed kernel.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "36")
            .docAttribute("audit-node-source-lines", "14293-14299")

        DocMarkdown(#"""
        §7.5 and §7.6, `tarboot`'s own copy. `tarboot` does not link
            `TarwinLoader`: it carries a copy of eighteen of its files in
            `tarboot/Sources/Tarboot/BootLoader/` (BO-025). Compared by script
            at 5653, eight are byte for byte the loader's, seven differ and three
            exist only there.
            Three differences are checks the loader has gained and the copy has
            not: a `PT_NOTE` header must carry virtual address 0
            (`tarwin-loader/Sources/TarwinLoader/ELF64.swift:153`; the copy's
            `ELF64.swift:147` does not ask); every dispatch set must have a
            member without features (`LoaderRecords.swift:170` to `:180`; absent
            from the copy); and `.tirinit` is a known section
            (`ELFSections.swift:45`; absent from the copy's list). The first
            two make `tarboot` accept what the kernel's loader would refuse;
            the third makes `tarboot` refuse a boot-set image that has
            initializers (`BootSetNativeImages.swift:22` inspects every native
            member with the copy). None touches a kernel image, which has no
            dispatch set and no initializer section. Recorded as drift between
            two implementations of §7.1 that no test compares.
            Since BO-085 the copy has the three checks (`ELF64.swift:153`,
            `LoaderRecords.swift:170` to `:180` and `ELFSections.swift:45` of
            `tarboot/Sources/Tarboot/BootLoader/`; `LoaderRecords.swift` and
            `ELFSections.swift` are byte for byte the loader's again), and
            `tarboot/tests/TarbootTests/LoaderParityTests.swift`, with one test
            each in `BootLoader-ELFTests.swift` and
            `BootLoader-LoaderRecordTests.swift`, compares the copy with
            `TarwinLoader` over real and damaged images, records, notes,
            signature envelopes and certificates. Removing any one of the three
            checks from the copy fails those tests (tried for each). The copy
            remains a copy.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "37")
            .docAttribute("audit-node-source-lines", "14300-14328")

        DocMarkdown(#"""
        §7.6: stands as cited (`KernelPositions`,
            `tarboot/Sources/Tarboot/Placement.swift:58`; the physical draw is
            `physicalBase`, `:100`, uniform over every aligned start of
            ordinary RAM).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "38")
            .docAttribute("audit-node-source-lines", "14329-14332")

        DocMarkdown(#"""
        Status stays Mechanism: every rule has code and host tests, and the
            rules of §7.5 and §7.6 run on the three targets at each boot; the
            five steps of §7.2 run in a kernel only in the hosted one, with its
            own admission and its own loader.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "39")
            .docAttribute("audit-node-source-lines", "14333-14336")

        DocMarkdown(#"""
        Read at 9418: the entry above on `CatalogImageProvider` (LD-145;
          written by the change of 9350) was compared with its sources and
          stands: `ImageLoadKernel` is declared in
          `tarwin-loader/loader-memory/Sources/TarwinLoaderMemory/CatalogImageProvider.swift`
          and conformed to only by `CatalogImageProviderTests` (searched the
          sources of `tessera-packages/tarwin` and `tessera/build`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "40")
            .docAttribute("audit-node-source-lines", "14337-14342")

        DocMarkdown(#"""
        Folded at 12129 (the change of 12041; read, tests not run), §7.6's
          uniform physical placement in the staged-image harness. The harness
          now enumerates every page-aligned position that holds the measured
          kernel image and draws one with `chooseKernelUniformIndex`, rejecting
          the biased tail and retrying with fresh words rather than folding it
          into low positions (`tarwin-image/Sources/tarwin-image-stage/main.swift:215`
          to `:228`; the primitive is `KernelStartupRandomization.swift:70` to
          `:78`). A seeded run keeps the historical first draw and derives only
          the retries, so an accepted placement is unchanged (`main.swift:156`
          to `:175`). **Scope:** this is the host staging harness, not a second
          production placement rule; tarboot's own sampler was already recorded
          above. No kernel image was rebuilt or booted here.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "41")
            .docAttribute("audit-node-source-lines", "14344-14355")

        DocMarkdown(#"""
        Folded at 13079 (FZ-038, the change of 13078; read, the target not run),
          §7.4's page-proof verification and §34.1's tampered-pages evidence. The
          `image-paging` fuzz target
          (`conformance/fuzz/Sources/ImageFuzz/ImagePagingFuzz.swift:5` to `:31`)
          drives `PageIntegrity` with hostile geometry, root, chunk-order,
          proof-shape and content mutations, using BLAKE3 reference input and
          published test-vector roots rather than roots reported by the
          implementation. Its oracle is an independent state machine: exactly the
          next chunk's complete untampered proof may be accepted, every other proof
          poisons the page, and a poisoned or complete page never accepts again.
          **Gaps:** this is malformed-input harness evidence, not a recorded fuzz
          result and not proof that the target loader performs the same verification
          in the kernel composition; the loader's target-execution evidence gaps
          stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "42")
            .docAttribute("audit-node-source-lines", "14357-14370")

        DocMarkdown(#"""
        Folded at 13119 (the change of 13118; read, test not run), §7.2 steps 3
          to 5's failure atomicity. `testAProtectionPlanMismatchUndoesTheWholeLoad`
          (`tarwin-loader/hosted/TarwinLoaderProtected/Tests/TarwinLoaderProtectedTests/ImageProcessLaunchTests.swift:364`
          to `:398`) uses a binder that reports success but replaces the protection
          plan, standing for a binder made for the wrong image or reservation. The
          expected outcome is `.planMismatch`, with the load storage unloaded, no
          live process or image record, no reservation mapping left, the frame
          count restored, staging zeroed and the same storage reusable for a correct
          launch. **Gaps:** this is hosted rollback evidence for one mismatch class,
          not target execution evidence and not a proof of every binder or mapping
          failure path; §7's target loader gaps stand.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "43")
            .docAttribute("audit-node-source-lines", "14372-14382")
    }
}
