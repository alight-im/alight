import DocKit

/// Specification audit for §9, Objects, handles and rights. Status: Mechanism.
///
/// Converted at full fidelity from `tessera-packages/tarwin/docs/spec-audit.md` lines 15423–15906.
/// The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end.
@DocPage(title: "§9 Objects, handles and rights — Mechanism", path: "tarwin/spec-audit/foundation/09-objects-handles-and-rights")
enum SpecAudit09ObjectsHandlesAndRights {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Status: Mechanism")
            .docAttribute("audit-status", "mechanism")

        DocText(#"""
        This page preserves every requirement audit, mechanism, partial-mechanism and gap assessment, evidence citation and unresolved gap from the markdown ledger. The original audit-entry order, hard-wrapped evidence lines and list nesting are preserved. Ledger prose is carried in DocKit markdown nodes, so inline code spans, emphasis and links remain exact markdown rather than being flattened or stripped. Markdown list markers are represented as typed DocKit list levels rather than substitute visible glyphs. A parent bullet continuation that resumes after nested rows is a separate unlisted node whose zero-based parent level is carried in `audit-continuation-level` metadata; its minimum continuation indentation is structural and removed, while every other continuation indentation remains exact. Every payload node carries one-based `audit-node-index` and exact `audit-node-source-lines` provenance metadata. Source span: `tessera-packages/tarwin/docs/spec-audit.md` lines 15423–15906. The markdown original remains canonical until the DocKit pipeline renders this tree end-to-end; this conversion does not delete or rewrite it.
        """#)
            .docAttribute("audit-source-path", "tessera-packages/tarwin/docs/spec-audit.md")
            .docAttribute("audit-source-lines", "15423-15906")
            .docAttribute("audit-source-sha256", "b73d39aa7b76939d28a99fa793dce28b74af131b0a73af0b4061d04a026c1f37")

        DocText("Requirement and evidence ledger").docHeading(1).tocID("requirement-and-evidence-ledger")

        DocMarkdown(#"""
        Folded at 16204 (the change of 16168; read, not run), §9. The object
          package's macOS host build is repaired and its tests gain kernel benchmark
          harnesses for handle-table, job-tree, cancellation, exception and revocation
          paths. No object type, right, handle layout or lifecycle rule changed; the
          value is scale evidence infrastructure. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "1")
            .docAttribute("audit-node-source-lines", "15425-15429")

        DocMarkdown(#"""
        Folded at 16161 (the change of 16115, RV-003; read, not run), §9.3 with
          LibTessera §3.5. Exact-handle cancellation no longer scans objects:
          revocation routing records the owning object koid and operation count for
          each exact process/handle edge in a fixed index, admission is
          reserve-publish-or-roll-back, close uses a read-only edge lookup before
          withdrawal, and a revoked edge finds exactly the operations admitted through
          it. This preserves the exact-cancellation rule at cost independent of the
          object population. Host behavior and scale benchmarks only; no linked kernel
          object space composes the router. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "2")
            .docAttribute("audit-node-source-lines", "15431-15439")

        DocMarkdown(#"""
        Folded at 15879 (the change of 15793, RV-001 and RV-002; read, not
          run), §9.1 with LibTessera §3.5. The new `tarwin-object/revoke`
          package makes rights transitions and revocation exact fixed-capacity
          object machinery: `Handle.replace` is a downgrade of the same
          capability rather than close-plus-create, duplicate/replace derivation
          refuses amplification and object-ceiling violations, and an operation
          records the rights it required at admission so replacement revokes
          only operations intersecting the rights withdrawn. Close still
          revokes the exact process/handle population; moving a handle withdraws
          the local name for future admissions without cancelling operations
          already admitted. The admission/close race is linearized by exact-name
          revalidation under the object operation lock immediately before
          publication. Host tests and embedded-profile evidence only; no linked
          kernel call path uses the package. No status change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "3")
            .docAttribute("audit-node-source-lines", "15441-15454")

        DocMarkdown(#"""
        Folded at 13568 (the change of 13330, GP-073; the section 22 entry has the
          test evidence), §9.5 with §25.4. Signed-note translation now maps the seven
          exact KMetal operation names to process entitlement bits 32 through 38,
          and the exact-name query requires the complete name in both the signed
          grants and the job ceiling (`tarwin-security/Sources/TarwinSecurity/CanonicalEntitlements.swift`,
          `tarwin-object/Sources/TarwinObject/Entitlements.swift`). The specification's
          §9.5 wildcard shorthand was corrected at 13548. The enforcement remains
          package/host evidence: the kernel compositions still do not create the
          resource registry or entitlement-bearing process objects of §9.5. No status
          change.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "4")
            .docAttribute("audit-node-source-lines", "15456-15465")

        DocMarkdown(#"""
        Folded at 13072 (EX-191, the change of 12996; read, not run), §9.3
          rule 2's type-and-rights check as one object publication.
          `KernelCallContext.withTypedObject`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift:488`)
          resolves kind and rights together through `pinWithinEpoch` inside one
          read epoch (`:439` to `:457`) and pins that exact object for the
          operation. The work-interval context uses it for interval and thread
          resolution (`tarwin-syscall/work-intervals/Sources/TarwinWorkIntervalKernel/KernelWorkIntervalContext.swift:33`),
          removing the close-and-reuse splice between a type-only lookup and a
          rights lookup; wrong type still precedes missing rights. Host tests
          cover the matrix. No object-model status changes.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "5")
            .docAttribute("audit-node-source-lines", "15467-15477")

        DocMarkdown(#"""
        §9.2: kind codes `tarwin-object/Sources/TarwinObject/ObjectKind.swift:24`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "6")
            .docAttribute("audit-node-source-lines", "15478-15478")

        DocMarkdown(#"""
        §9.3: handle value layout `tarwin-object/Sources/TarwinObject/Handle.swift:36`,
          table limit `Handle.swift:2`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "7")
            .docAttribute("audit-node-source-lines", "15479-15480")

        DocMarkdown(#"""
        §9.4: `Resource.swift:4`. §9.5: `Entitlements.swift`,
          `tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "8")
            .docAttribute("audit-node-source-lines", "15481-15482")

        DocMarkdown(#"""
        §9.6: observers in arming order `SignalObservers.swift:77`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "9")
            .docAttribute("audit-node-source-lines", "15483-15483")

        DocMarkdown(#"""
        §31 row "Grants and presence": `ObjectHeader.swift:52` strips `Transfer`
          and `Duplicate` from `Presence`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "10")
            .docAttribute("audit-node-source-lines", "15484-15485")

        DocMarkdown(#"""
        Re-read clause by clause at 2481 (files are in
          `tarwin-object/Sources/TarwinObject/`).
          §9.1: the header is `ObjectHeader` (`ObjectHeader.swift:29` to `:39`:
          koid, owning job, kind, maximum rights, references, handle references,
          signal bits); koids come from `KoidSource` (`:4`), a counter that is
          never reused. In-flight operations and their `Cancelled` completion:
          `OperationCancellation.swift:9`. Outside tests and tools, headers are
          constructed by the hosted kernel
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:117`,
          `MemoryObjects.swift:106`) and for services
          (`tarwin-ipc/Sources/TarwinIPCChannels/ServiceBindings.swift:128`); the
          linked kernel image creates no object.
          §9.2: all codes 19 to 32 are constants in `ObjectKind.swift`. **Gap:**
          no source outside that file (tests aside) names `TarwinKind.stream`
          (14), `.wakeLock` (15), `.ring` (29), `.workInterval` (30) or
          `.performanceSession` (31), and none passes those codes as a literal
          `kind:`; so no source creates a header of those five types or checks a
          handle for them (the ring, work-interval and counter mechanisms exist
          without being objects a handle can name).
          §9.3 rule 1: `Handle.swift:39` is the stated expression; 0 is refused at
          `:60`. Rule 3: `Handle.swift:2`, `:3`, and the job ceiling
          `JobTree.swift:42`, `:80`. Rule 4: lookups under a read epoch and a
          writer lock for changes, `HandleTable.swift:161` to `:164`. **Gap, rule
          1 "`salt` (8 bits) is chosen randomly when the process is created":**
          `HandleTable.init(storage:salt:)` (`HandleTable.swift:186`) takes the
          salt from its caller, and the one kernel that creates processes passes
          the process counter
          (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:244`,
          `LaunchExecution.swift:38`, `:231`: `UInt8(truncatingIfNeeded:
          nextProcess)`), which is predictable.
          §9.4: the ten kinds `Resource.swift:3`; `ResourceDirectory` (`:37`)
          registers resource objects until sealed and answers `authorizes`
          (`:95`). **Gap:** three kinds are checked through it, `network`
          (`tarwin-net/Sources/TarwinNet/ApplicationPolicy.swift:10`), `probe`
          (`tarwin-probe/Sources/TarwinProbe/ObjectAuthority.swift:44`) and
          `debug` (`tarwin-trace/Sources/TarwinTrace/ObjectAuthority.swift:22`);
          `KernelResourceSpace`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/ResourceSpace.swift:23`)
          now creates fixed-storage Resource objects, registers them before sealing
          and unregisters one on final destruction through a bound
          `KernelObjectSpace`. **Remaining gap:** no linked boot composition
          constructs and binds that space, records the protected rights of section
          25.2, or gives the handles to `tessera.init`, so no resource is yet
          "created by the kernel at boot and given to `tessera.init`" in the kernel
          image, and no call checks `Launch`, `DeviceRoot`, `Namespace`, `Power`,
          `Clock`, `Security` or `Hypervisor` through it.
          §9.5: see §25 (the entitlement functions are not called outside tests).
          §9.6: `SignalObserverSet` (`SignalObservers.swift:85`), one-shot and
          repeating modes (`:4`).
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "11")
            .docAttribute("audit-node-source-lines", "15486-15534")

        DocMarkdown(#"""
        Re-read clause by clause at 3607, caller by caller (searches outside
          tests, benchmarks and `conformance/`; files without a folder are in
          `tarwin-object/Sources/TarwinObject/`). Since 2481 the kernel call
          context exists (`tarwin-syscall/providers/Sources/TarwinCallKernel`,
          with `tarwin-ipc/kernel`, `tarwin-device/kernel` and
          `tarwin-gpu/gpu-kernel` over it), and it is a second maker of
          objects beside the hosted kernel. The linked kernel
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel`) still names none
          of `ObjectHeader`, `HandleTable`, `KoidSource` or `ResourceDirectory`.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "12")
            .docAttribute("audit-node-source-lines", "15535-15543")

        DocMarkdown(#"""
        §9.1. Headers are now also constructed by the kernel call context:
            events and event pairs (`TarwinCallKernel/ObjectSpace.swift:232`,
            `:241`), the root job, jobs and processes (`TaskSpace.swift:146`,
            `:336`, `:493`), threads (`ThreadSpace.swift:130`), channels and
            ports (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelChannelSpace.swift:309`,
            `KernelPortSpace.swift:224`), device slots and register ranges
            (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:310`,
            `:329`) and fences (`tarwin-gpu/Sources/TarwinGPU/FenceCalls.swift:343`).
            **Gap ("a kernel object identifier ... unique for the boot"):** a
            `KoidSource` is constructed by the hosted kernel only
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:27`);
            the spaces above take theirs from whoever composes them, and nothing
            does outside tests. **Gap ("its signal state and observers"):** the
            header holds the signal word (`ObjectHeader.swift:39`) and no
            observers; see §9.6. **Gap ("destruction cancels in-flight
            operations, which complete with `Cancelled`"):**
            `ObjectOperationCancellationSet` (`OperationCancellation.swift:83`)
            is named by no source but its own file. The kernel call context
            passes the event on instead (`CallMachine.invalidated(process:name:)`,
            `TarwinCallKernel/CallMachine.swift:68`), and `CallMachine` has no
            conformer outside tests and the LibTessera target probe; the hosted
            kernel cancels network operations only
            (`tarwin-net/Sources/TarwinNet/NetWorker.swift:880`, `:986`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "13")
            .docAttribute("audit-node-source-lines", "15544-15566")

        DocMarkdown(#"""
        §9.2, since EX-156: `TarwinKind.stream` is now created and checked by
            `tarwin-syscall/streams` (`KernelStreamSpace.create`,
            `KernelStreamContext.hold`); the statement below stands for the
            other four types.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "14")
            .docAttribute("audit-node-source-lines", "15567-15570")

        DocMarkdown(#"""
        §9.2. Repeated per type: `TarwinKind.stream` (14), `.wakeLock`
            (15), `.ring` (29), `.workInterval` (30) and `.performanceSession`
            (31) are still named by no source but `ObjectKind.swift`, and no
            source passes those codes as a literal `kind:`. The other types
            each have a source that names them: 1 to 13 and 16 in the call
            providers, `tarwin-ipc`, `tarwin-net`, `trfs` and the hosted
            kernel; 19 to 23 in `tarwin-device`; 24 and 25 in
            `tarwin-hv/Sources/TarwinHVCalls`; 26 in `tarwin-probe`; 27 in
            `Resource.swift`, `KernelDeviceContext.swift` and
            `ProcessCreation.swift`; 28 in `tarwin-ipc/Sources/TarwinIPCChannels`;
            32 in `tarwin-gpu`. A `VirtualMachine`, `VirtualCpu`, `Probe`,
            `Interrupt`, `DmaBuffer`, `IommuDomain` or `Resource` header is
            constructed by no source outside tests, the conformance programs
            and a driver test tool (`drivers/virtio/Tools/BlockQTest`): those
            types are checked on handles, and nothing makes the object.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "15")
            .docAttribute("audit-node-source-lines", "15571-15585")

        DocMarkdown(#"""
        §9.3 rule 1. The expression is `Handle.swift:39` and
            `HandleTable.swift:299`. The salt gap stands for the hosted kernel
            (`Kernel.swift:244`, `LaunchExecution.swift:38`, `:231`, the process
            counter). The kernel call context takes it with the image the
            machine prepares (`ProcessImage.salt`,
            `TarwinCallKernel/ProcessCreation.swift:21`, "drawn from the
            kernel's entropy source"; passed on at `:200`), so the rule holds
            there when a machine supplies a random byte; no machine exists
            outside tests. Not in the specification and not in
            [decisions](decisions.md): an entry whose 36-bit generation is used
            up is retired and never named again (`HandleTable.swift:404`,
            `:482`; `Handle.swift:38`), which keeps "never reused" names at the
            cost of the slot.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "16")
            .docAttribute("audit-node-source-lines", "15586-15598")

        DocMarkdown(#"""
        §9.3 rule 2. In the kernel call context a handle is resolved by
            `pinWithinEpoch(name, kind:need:)` with the type and the rights the
            call needs, and the three errors are told apart (for example
            `TarwinCallKernel/CallContext.swift:369` to `:374`,
            `ProcessCreation.swift:89` to `:93`). Not checked call by call
            here; section 10's entry lists the calls without a provider.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "17")
            .docAttribute("audit-node-source-lines", "15599-15604")

        DocMarkdown(#"""
        §9.3 rule 3. `JobPolicy.handlesPerProcess` and its default
            (`JobTree.swift:6`, `:79`), refused above 1,048,576 at `:42` and at
            `Job.setPolicy` (`tarwin-syscall/providers/Sources/TarwinObjectCalls/JobControlCalls.swift:68`).
            The table's storage comes with the prepared image
            (`ProcessStorage`), so its size is the machine's.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "18")
            .docAttribute("audit-node-source-lines", "15605-15609")

        DocMarkdown(#"""
        §9.3 rule 4. As recorded.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "19")
            .docAttribute("audit-node-source-lines", "15610-15610")

        DocMarkdown(#"""
        §9.4. Two more kinds are checked through `ResourceDirectory`:
            `Launch` at `Process.create`
            (`TarwinCallKernel/ProcessCreation.swift:96`, `proveLaunch`) and
            `DeviceRoot` at the device-slot calls
            (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:208`);
            `Power` has an authority type
            (`tarwin-power/Sources/TarwinPowerPolicy/Authority.swift:11`). That
            makes six of ten: `Namespace`, `Clock`, `Security` and `Hypervisor`
            are checked by nothing. **Gap ("Resources are created by the kernel
            at boot and given to `tessera.init`"):** unchanged, and now with a
            second half. `ResourceDirectory(slots:)` is called by no source
            outside tests, `KernelTaskSpace.bind(resources:)`
            (`TaskSpace.swift:203`) has no caller, so in every composition
            `Process.create` answers `AccessDenied` (`ProcessCreation.swift:82`:
            "any resource before the registry is bound"). The protected copy of
            the same registry (`ProtectedResourceDirectory`,
            `tarwin-security/Sources/TarwinSecurity/ProtectedRecordTables.swift:391`;
            `createResource`, `sealResources`,
            `tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift:284`,
            `:292`) records kind, object and rights in gated pages; nothing
            calls it outside tests, and no source consults both, so which of
            the two registries answers a check is not composed.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "20")
            .docAttribute("audit-node-source-lines", "15611-15632")

        DocMarkdown(#"""
        §9.5. The entry above ("not called outside tests") is out of date.
            The intersection is `ProcessExecution.effectiveEntitlements`
            (`ProcessExecution.swift:264`), and it is asked at thread creation
            for `tessera.scheduling.realtime`
            (`TarwinCallKernel/ThreadSpace.swift:322`), at endpoint creation
            for the network entitlements
            (`tarwin-net/Sources/TarwinNet/EndpointCalls.swift:13`,
            `NetWorker.swift:1288`), at the driver memory calls
            (`tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift:17`,
            `:299`, `:1032`) and for Ember
            (`tarwin-gpu/Sources/TarwinGPU/Context.swift:54`). **Gap:**
            `TarwinEntitlement.tirDynamic` and `.hypervisor` are named by no
            source but `Entitlements.swift`: nothing checks "dynamic code
            (`tessera.tir.dynamic`)" or "virtualization (`tessera.hypervisor`)"
            at a call (`virtualMachineCreationPermitted`,
            `tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift:21`,
            has no caller). `Process.create` narrows the executable's
            entitlements by a word of the request
            (`ProcessCreation.swift:202`), which the section does not mention
            and which can only remove. See §25 for where the executable's set
            comes from.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "21")
            .docAttribute("audit-node-source-lines", "15633-15653")

        DocMarkdown(#"""
        §9.6. Two observer sets exist. The one this entry cited,
            `SignalObserverSet` (`SignalObservers.swift:85`), is constructed
            only by the coverage tool
            (`tarwin-object/Sources/TarwinObjectCoverage/Coverage.swift:105`).
            The one in use is `SignalObservers`
            (`tarwin-ipc/Sources/TarwinIPCObservers/SignalObservers.swift:42`,
            "One FIFO beside each observable header", one-shot and repeating,
            delivered in arming order), held in a `SignalRegistry` that the
            hosted kernel alone constructs
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:108`);
            so "Observers are kept in the object" is met by a table keyed by
            the object, an unrecorded choice. `Object.wait`: the provider is
            `ObjectWaitCalls`
            (`tarwin-syscall/providers/Sources/TarwinKernelCalls/ObjectWaitCalls.swift:37`),
            with contexts in the hosted kernel
            (`TarwindKernel/Calls.swift:261`) and in the kernel call context
            (`TarwinCallKernel/CallContext.swift:355`), where sleepers wait on
            an address queue keyed by the object and are woken on a signal
            change (`wakeObjectWaiters`). **Gap, `Object.waitAsync` in the
            kernel call context:** two providers answer call 80,
            `WaitAsyncCalls` (`tarwin-ipc/Sources/TarwinIPCObservers/WaitAsyncCalls.swift:16`,
            context `SignalCaller`, implemented by the hosted kernel,
            `TarwindKernel/TimerIntegration.swift:73`) and
            `ObjectWaitAsyncCalls`
            (`tarwin-syscall/providers/Sources/TarwinObjectCalls/ObjectWaitAsyncCalls.swift:36`,
            context `ObjectWaitAsyncContext`), and the second has no conformer
            at all. In the kernel call context a signal change ends at
            `CallMachine.signalsChanged` (`CallMachine.swift:73`: "deliver its
            asynchronous observers in arming order"), which nothing implements
            outside tests.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "22")
            .docAttribute("audit-node-source-lines", "15654-15683")

        DocMarkdown(#"""
        Status stays Mechanism.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "23")
            .docAttribute("audit-node-source-lines", "15684-15684")

        DocMarkdown(#"""
        Folded at 4111 (IP-072, the change of 4047; read, tests not run),
          §9.6: the gap "`Object.waitAsync` in the kernel call context" above is
          narrowed. `KernelObserverSpace`
          (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelObserverSpace.swift:87`)
          pools one list of eight observers per observed object, found from the
          koid, and `KernelObserverContext` conforms to `SignalCaller`
          (`KernelObserverContext.swift:104`), so `WaitAsyncCalls` composes over
          the kernel call context; `settle` delivers in arming order to the
          ports the observers name
          (`kernel/Tests/TarwinIPCKernelTests/ObserverSpaceTests.swift`, with
          `ObserverSpaceBenchmarkTests.swift`). **Gaps that stand:** nothing
          outside `tarwin-ipc` and its tests constructs the space or the
          context; a signal change still reaches the space only through
          `CallMachine.signalsChanged`, and `CallMachine` has no conformer
          outside tests and probes (section 12, the re-read of 3778); the
          package's README lists as not done signal waits submitted through a
          port's ring, cancellation when the name an observer was armed through
          is closed, and timer objects; the second provider of call 80,
          `ObjectWaitAsyncCalls`, still has no conformer of its context.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "24")
            .docAttribute("audit-node-source-lines", "15685-15703")

        DocMarkdown(#"""
        Folded at 5363 (IP-075, the change of 5319; read, tests not run),
          §9.1 (a close cancels the asynchronous operations started through
          the name): the native kernel's port space now does it for every
          operation that reserves a completion slot. `KernelPortSpace` takes
          optional `portOwners` storage, one `PortOwnerEntry` per completion
          slot (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelPortSpace.swift:42`,
          `:159`), chains each slot under the (process, name) it was reserved
          through from a journal `CompletionPort.takeNewOwner` hands out
          (`tarwin-ipc/Sources/TarwinIPC/CompletionPort.swift:363`), and
          `invalidated(process:name:)` (`KernelPortSpace.swift:471`) queues
          the name's entries for `settle`, which cancels what is still pending
          through `CompletionPort.cancel(owner:)` (`:374`) and the machine's
          `cancelOperation`. Tests `NameCloseTests` (eight: observers, timers,
          duplicates, another process, a closed port) and
          `NameCloseBenchmarkTests`. This closes, for the package, the item
          the IP-072 and IP-074 entries of sections 9 and 16 list as not
          covered ("cancellation when the name an observer was armed through
          is closed"). **Gaps that stand:** a space made without `portOwners`
          cancels nothing (`:101`), and nothing outside the tests makes one
          with it; the call arrives through `CallMachine.invalidated`
          (`tarwin-syscall/providers/Sources/TarwinCallKernel/CallContext.swift:165`),
          whose only conformer outside tests is the conformance guest's, an
          empty function (`conformance/guest/Sources/GuestCases/Syscalls.swift:242`);
          `TarwinIPCKernel` is not in the linked kernel's module list.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "25")
            .docAttribute("audit-node-source-lines", "15705-15728")

        DocMarkdown(#"""
        Re-read clause by clause at 10344, caller by caller, last re-read at
          3607 (searches of the Swift sources of `tessera-packages/tarwin` and
          `tessera-packages/tessera/build` outside tests, benchmarks, the
          coverage tool and `conformance/`; files without a folder are in
          `tarwin-object/Sources/TarwinObject/`). The linked kernel
          (`tessera/build/tarwin-kernel/Sources/TarwinKernel`, twelve files)
          still names none of `ObjectHeader`, `HandleTable`, `KoidSource` or
          `ResourceDirectory`, and no source outside tests constructs any
          `Kernel…Space`: the kernel call context is composed by tests, by
          LibTessera's target probe and by the conformance guest only.
        """#)
            .docListItem(level: 1)
            .docAttribute("audit-list-level", "0")
            .docAttribute("audit-node-index", "26")
            .docAttribute("audit-node-source-lines", "15729-15738")

        DocMarkdown(#"""
        §9.1. The header is as recorded (`ObjectHeader.swift:28` to `:39`),
            and a name of up to 64 bytes beside it (`:40` to `:50`), which the
            section's list does not have and LibTessera's `Object.setName`
            needs. Makers of headers since 3607, each in a kernel space over
            the call context: memory objects
            (`tarwin-mm/memory-kernel/Sources/TarwinMemoryKernel/KernelMemorySpace.swift:272`),
            timers (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelTimerSpace.swift:372`),
            nodes, files and watches (`trfs/kernel/Sources/TRFSKernel/KernelFileSpace.swift:303`),
            streams (`tarwin-syscall/streams/Sources/TarwinStreamKernel/KernelStreamSpace.swift:571`,
            `:574`), wake locks
            (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/KernelPowerSpace.swift:538`),
            probes (`tarwin-probe/probe-kernel/Sources/TarwinProbeKernel/KernelProbeSpace.swift:253`),
            performance sessions
            (`tarwin-trace/counters/session-kernel/Sources/TarwinCounterKernel/KernelCounterSpace.swift:131`),
            and interrupts, IOMMU domains and DMA buffers
            (`tarwin-device/kernel/Sources/TarwinDeviceKernel/KernelDeviceSpace.swift:620`,
            `:633`, `:1031`, `:1301`). **Gap ("unique for the boot") stands:**
            `KoidSource()` is constructed by the hosted kernel
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:27`)
            and a driver test tool; every space takes a pointer to one from
            its composer, and uniqueness across spaces is the composer's to
            give by passing the same one. The source itself never reuses a
            value and refuses at the last one (`ObjectHeader.swift:11` to
            `:18`). **Gap ("its signal state and observers") stands:** the
            header has the signal word and no observers (§9.6 below). **Gap
            ("destruction cancels in-flight operations") stands in part:**
            `ObjectOperationCancellationSet` is still named by no source but
            its own file. What exists is cancellation when a name is closed,
            in `KernelPortSpace.invalidated` (the entry of 5363), and that
            entry's statement that the conformance guest's machine answers it
            with an empty function is out of date: `CallGuestMachine` passes
            it to the port space and passes signal changes to the observer
            space (`conformance/guest/Sources/GuestCases/Syscalls.swift:377`,
            `:471`, `:474`), so on the three targets the guest's cases run
            both. No kernel does.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "27")
            .docAttribute("audit-node-source-lines", "15739-15773")

        DocMarkdown(#"""
        §9.2. Of the five types the entry of 3607 found named by nothing,
            three now have a maker and a checker: `stream` (14, since EX-156),
            `wakeLock` (15, `KernelPowerSpace.swift:538`) and
            `performanceSession` (31, `KernelCounterSpace.swift:131`, checked
            at `KernelCounterContext.swift:103`). **Gap, stands for two:**
            `TarwinKind.ring` (29) and `.workInterval` (30) are named by no
            source but `ObjectKind.swift`, and no source passes 29 or 30 as a
            literal kind. The rings of a port exist
            (`tarwin-ipc/kernel/Sources/TarwinIPCKernel/KernelRingObjects.swift`,
            reached through the port's handle) and work intervals exist in
            the scheduler (`tarwin-sched/Sources/TarwinSched/WorkInterval.swift`);
            neither is an object a handle of its own type names, which is
            what the table's rows 29 and 30 state. Of the types the same
            entry found checked and never made, `Probe`, `Interrupt`,
            `DmaBuffer` and `IommuDomain` now have makers (above). **Gap,
            stands for three:** no source makes a `VirtualMachine` (24),
            `VirtualCpu` (25) or `Resource` (27) header. The first two are
            resolved on handles
            (`tarwin-hv/Sources/TarwinHVCalls/MachineCalls.swift:272`, `:289`)
            and created by a context protocol (`createVirtualMachine`, `:36`)
            with no conformer outside tests; the third is §9.4's gap.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "28")
            .docAttribute("audit-node-source-lines", "15774-15794")

        DocMarkdown(#"""
        §9.3 rule 1. Unchanged: the expression `Handle.swift:39` and
            `HandleTable.swift:299`; the hosted kernel still passes the
            process counter as the salt (`Kernel.swift:245`,
            `LaunchExecution.swift:38`, `:231`), and the kernel call context
            takes it with the prepared image
            (`tarwin-syscall/providers/Sources/TarwinCallKernel/ProcessCreation.swift:21`,
            `:190`), which nothing prepares outside tests. The conformance
            guest's tables have constant salts (for example
            `conformance/guest/Sources/GuestCases/Gpu.swift:120`), which is a
            harness and not a process creation. The **gap** ("chosen randomly
            when the process is created") stands for every composition that
            runs.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "29")
            .docAttribute("audit-node-source-lines", "15795-15806")

        DocMarkdown(#"""
        §9.3 rules 2 to 4. As recorded: `pinWithinEpoch(name, kind:need:)`
            with the three errors told apart, now also in the spaces listed
            under §9.1 (for example
            `tarwin-syscall/providers/Sources/TarwinCallKernel/ResourceProof.swift:29`
            to `:34`); the ceiling `Handle.swift:2` and `JobTree.swift:42`,
            the default and the narrowing `JobTree.swift:79`; lookups in a
            read epoch.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "30")
            .docAttribute("audit-node-source-lines", "15807-15813")

        DocMarkdown(#"""
        §9.4. Eight of the ten kinds are now checked through
            `ResourceDirectory.authorizes` (`Resource.swift:95`), where the
            entry of 3607 counted six: `Launch`
            (`TarwinCallKernel/ProcessCreation.swift:85`, through
            `proveResource`, `ResourceProof.swift:22`), `DeviceRoot`
            (`KernelDeviceSpace.swift:459`), `Namespace`
            (`trfs/kernel/Sources/TRFSKernel/KernelFileSpace.swift:251`),
            `Power` (`tarwin-power/Sources/TarwinPowerPolicy/Authority.swift:11`),
            `Clock` (`tarwin-syscall/providers/Sources/TarwinTimeKernel/KernelTimeContext.swift:67`),
            `Debug` (`tarwin-trace/Sources/TarwinTrace/ObjectAuthority.swift:22`,
            and for a system-wide performance session,
            `KernelCounterContext.swift:84`), `Probe`
            (`tarwin-probe/probe-kernel/Sources/TarwinProbeKernel/KernelProbeContext.swift:36`)
            and `Network` (`tarwin-net/Sources/TarwinNet/ApplicationPolicy.swift:10`).
            **Gap:** `Security` and `Hypervisor` are checked by nothing. The
            hypervisor's admission takes "has the resource" as a Boolean
            (`admitGuest`, `tarwin-hv/Sources/TarwinHV/Guest.swift:78`), and
            `admitGuest` has no caller outside tests but its own overload
            (`:96`). **Gap ("Resources are
            created by the kernel at boot and given to `tessera.init`")
            stands whole:** `ResourceDirectory(slots:)` is called by no source
            outside tests, `KernelTaskSpace.bind(resources:)`
            (`TarwinCallKernel/TaskSpace.swift:221`) has no caller, no source
            makes a header of kind 27, and the protected copy's
            `createResource` and `sealResources`
            (`tarwin-security/security-kernel/Sources/TarwinSecurityKernel/ProtectedData.swift:284`,
            `:292`) are called only by the hosted wrapper of the same names.
            So each of the eight checks answers `AccessDenied` in every
            composition that is not a test: the privileged calls are refused
            to everyone, which is safe and is not the section. "They never
            reach applications" rests on `maximumRights` having `Transfer`
            and no `Duplicate` (`Resource.swift:45`), so a resource moves and
            is never copied; nothing but `tessera.init`'s own conduct keeps
            it from being sent to an application, and no `tessera.init`
            exists to hold one.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "31")
            .docAttribute("audit-node-source-lines", "15814-15848")

        DocMarkdown(#"""
        §9.5. The intersection is `ProcessExecution.effectiveEntitlements`
            (`ProcessExecution.swift:264`) with `permitsEntitlement` (`:271`).
            Checked at a call: real-time scheduling
            (`TarwinCallKernel/ThreadSpace.swift:378`, `ThreadSpawn.swift:113`),
            the network endpoints (`tarwin-net/Sources/TarwinNet/EndpointCalls.swift:13`),
            the driver memory calls
            (`tarwin-mm/calls/Sources/TarwinMMCalls/MemoryCalls.swift:320`,
            `:1081`), the GPU entitlements
            (`tarwin-gpu/Sources/TarwinGPU/Context.swift:191`) and, since
            TW-038, the two power entitlements
            (`tarwin-power/power-kernel/Sources/TarwinPowerKernel/KernelPowerContext.swift:61`,
            `:62`). **Gap, stands:** `TarwinEntitlement.tirDynamic` and
            `.hypervisor` are named by no source but `Entitlements.swift`
            (the first also in `jobCeiling`, which only removes it):
            "dynamic code (`tessera.tir.dynamic`)" and "virtualization
            (`tessera.hypervisor`)" are enforced at no system call.
            `virtualMachineCreationPermitted`
            (`tarwin-security/Sources/TarwinSecurity/EntitlementOperations.swift:21`)
            still has no caller, and the sealed dynamic-code rule of
            `tarwin-security` (`Trust.swift:59`) is asked only by the compile
            service's own function, not by a call that maps executable
            memory.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "32")
            .docAttribute("audit-node-source-lines", "15849-15870")

        DocMarkdown(#"""
        §9.6. Unchanged in kind. Observers are in a table keyed by the
            object, not in the object: `KernelObserverSpace` for the kernel
            call context (constructed by no source outside tests and the
            conformance guest) and `SignalRegistry` for the hosted kernel
            (`tessera/build/tarwin-hosted/Sources/TarwindKernel/Kernel.swift:109`);
            `SignalObserverSet` of `tarwin-object` is still constructed only
            by the coverage tool and one conformance case. "Kept in the object" against "found from
            the koid" is a difference a caller cannot see, and it is still in
            no row of [decisions](decisions.md). The second provider of call
            80, `ObjectWaitAsyncCalls`
            (`tarwin-syscall/providers/Sources/TarwinObjectCalls/ObjectWaitAsyncCalls.swift:36`),
            still has no conformer of `ObjectWaitAsyncContext` but its test's
            fixture: it is a provider nothing composes, beside the one in use
            (`WaitAsyncCalls`).
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "33")
            .docAttribute("audit-node-source-lines", "15871-15884")

        DocMarkdown(#"""
        Nothing in the section's text was found wrong or out of date; no
            text was changed. Status stays Mechanism: every rule but the
            creation of resources, two object types and two entitlement
            checks has package code with host tests, and no linked kernel
            runs any of it.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "34")
            .docAttribute("audit-node-source-lines", "15885-15889")

        DocMarkdown(#"""
        Narrowed by EX-188 and EX-189: `workInterval` (30) now has a
            maker and a checker in `tarwin-syscall/work-intervals`.
            `KernelWorkIntervalSpace` creates the object behind a handle whose
            maximum rights are duplicate, transfer, write, manage and inspect;
            `KernelWorkIntervalContext` resolves the type before the rights
            for create's callers, join, leave, begin and complete; destruction
            empties the group before the slot waits out the handle-read epoch.
            The scheduler side charges one accounting slice through the thread
            index and reports the group's boost. The behavioral tests run the
            native call context, the rights refusals, epoch/state refusals,
            charging, destruction and pool exhaustion; the benchmark compares
            the operations among 16 and 4,096 standing intervals. **Gaps that
            stand:** `ring` (29) is still no object a handle of its own type
            names; no kernel composition constructs `KernelWorkIntervalSpace`
            or conforms to `WorkIntervalMachine`; and the scheduler's
            frequency hook is not yet driven from the space outside tests, so
            this is still Mechanism rather than a running kernel path.
        """#)
            .docListItem(level: 2)
            .docAttribute("audit-list-level", "1")
            .docAttribute("audit-node-index", "35")
            .docAttribute("audit-node-source-lines", "15890-15906")
    }
}
