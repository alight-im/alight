import DocKit

/// DocKit conversion of `HV-015` from the Tarwin implementation decision ledger.
///
/// The markdown source remains canonical until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders this tree end-to-end.
@DocPage(title: "HV-015 — The train-private typed hypervisor syscall ABI encodes §23.3 directly in integer words.", path: "tarwin/decisions/hv/hv-015-the-train-private-typed-hypervisor-syscall-abi-encodes-2972e8aa")
enum DecisionHV015TheTrainPrivateTypedHypervisorSyscall2972E8AA {
    static let content: [DocNode] = DocContentBuilder.build {
        DocText("Decision").docHeading(1).tocID("decision")

        DocMarkdown(#"""
        The train-private typed hypervisor syscall ABI encodes §23.3 directly in integer words. `VirtualMachine.create` is `(architecture, interruptController, addressBits, cpuFeatures, flags)` with architecture 1=aarch64, 2=x64, 3=rv64; controller 1=vGICv3-with-ITS, 2=local-APIC, 3=AIA/IMSIC; flags bit 0=nested and bit 1=confidential. Creation and vCPU creation return the new handle in result word one. VM map, unmap, device assignment and vCPU creation require Manage; dirty-log read requires Read; interrupt injection and run cancellation require Signal; vCPU entry requires Manage. `map` is `(vm, memory, offset, length, guestAddress, permissions)` with permission bits 1/2/4 meaning guest read/write/execute; `unmap` is `(vm, guestAddress, length)`. Memory and DeviceSlot handles are secondary handles resolved in the same caller-table epoch: a Memory handle must carry every requested guest permission bit as the corresponding generic memory right, and a DeviceSlot handle must carry Manage. `dirtyLog` is `(vm, guestAddress, length, userWords, userWordCount)`: userWordCount is exactly ceil((length / pageSize) / 64) and at most 64 little-endian bitmap words, so LibTessera chunks larger ranges while the kernel validates the complete syscall range before consuming or publishing any dirty state. `injectInterrupt` is `(vm, kind, first, second, third)`: kind 0 is a line in `first` with the other operands zero, and kind 1 is an architecture-specific message triple. `run` is `(cpu, userExitWords)` and publishes a fixed twelve-word little-endian exit record: reason, address, width, flags (bit zero=write), data, target register, port, port flags, port count, port memory address, scalar-OUT port data, and packed hypercall metadata. Exit reasons are 1=MMIO, 2=port-I/O, 3=hypercall, 4=system-register/CSR, 5=wait, 6=guest exception, 7=debug, 8=shutdown, 9=reset, 10=canceled. Port flags carry width in bits 0...7 then input/string/repeated/immediate-port at bits 8...11. Hypercall metadata carries kind 1=HVC, 2=VMCALL, 3=VMMCALL, 4=SBI ECALL in bits 0...7, the HVC immediate in bits 8...23 and AArch32 HVC in bit 63. Output buffers are validated and pinned before VM/vCPU state is entered or consumed, and no failure publishes a partial user record. Statuses use the train's existing codes: invalid argument 1, invalid handle 2, wrong type 3, access denied 4, unsupported feature 10, busy 22, bad state including wrong creator thread 23, out of memory 30 and quota/object limit 32.
        """#)

        DocText("Reason").docHeading(1).tocID("reason")

        DocMarkdown(#"""
        Section 23.3 names the object operations but does not choose the private syscall word layout, output representation, rights split or bounded dirty-log transfer. Register-sized operands avoid tail copying on all three architectures. A fixed bounded bitmap chunk preserves atomic user publication without implicit kernel allocation or unbounded pinned work; chunk iteration remains proportional to the requested range rather than machine history. Explicit little-endian words keep host structure layout out of the train-private interface, while carrying architectural port and hypercall metadata in separate words avoids compressing unrelated exit facts into ambiguous generic fields. The rights split follows object operation authority: inspection for dirty state, signaling for asynchronous interrupt/cancel control, and management for mutations or entry.
        """#)

        DocText("Source provenance").docHeading(1).tocID("source-provenance")

        DocText(#"""
        Converted from `tessera-packages/tarwin/docs/decisions.md`, line 1538, in the ledger section `Tarwin implementation decisions — 26.11.1`.

        The original markdown row remains the canonical source of this decision until the coordinated markdown-retirement migration; the strict DocKit pipeline already renders the converted tree end-to-end.
        """#)
    }
}
