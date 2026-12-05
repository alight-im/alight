#if TARBOOT_TEST_CPU
  import Tarboot
  #if TARBOOT_TEST_PSCI
    import TarwinBoot
    @_extern(c, "tarboot_psci_version") private func version() -> UInt64
    @_extern(c, "tarboot_psci_affinity") private func affinity(_ id: UInt64) -> UInt64
    @_extern(c, "tarboot_affinity_id") private func mpidr() -> UInt64

    func bootCPUOnly(_ ids: UnsafeBufferPointer<FirmwareProcessor>) -> Bool {
      let packed = version()
      guard packed <= UInt64(UInt32.max) else { return false }
      let bootID = mpidr() & 0xff00_ffffff
      return admitAArch64SecondaryCPUHold(
        inventory: ids, bootHardwareID: bootID,
        packedPSCIVersion: UInt32(truncatingIfNeeded: packed)
      ) { id in
        switch affinity(id) {
        case 0: return .on
        case 1: return .off
        default: return nil
        }
      } != nil
    }
  #endif
  #if arch(x86_64)
    import TarwinArchX64
  #endif

  @_extern(c, "tarwin_processor_snapshot")
  private func snapshot(_ out: UnsafeMutablePointer<UInt64>)

  func processorEvidence(console: UnsafeRawPointer, output: Output) -> Bool {
    var words = InlineArray<36, UInt64>(repeating: 0)
    return withUnsafeMutableBytes(of: &words) { raw in
      let v = raw.bindMemory(to: UInt64.self)
      snapshot(v.baseAddress!)
      #if arch(arm64)
        guard let features = admitAArch64ProcessorEvidence(UnsafeBufferPointer(v)) else { return false }
        if features.mandatory {
          writeDiagnostic("TARWIN-CPU-AARCH64-BASE-EL2\r\n", console: console, output: output)
        } else {
          writeDiagnostic("TARWIN-CPU-AARCH64-INSUFFICIENT\r\n", console: console, output: output)
          writeDiagnostic("TARWIN-B0004\r\n", console: console, output: output)
        }
        return features.mandatory
      #elseif arch(x86_64)
        guard v[0] >= 7, v[4] >= 0x8000_0001 else { return false }
        writeDiagnostic("TARWIN-CPU-CPUID-SNAPSHOT\r\n", console: console, output: output)
        #if TARBOOT_TEST_TSC_REFUSAL
          // Never alter a firmware-owned timer, even on a capable machine.
          guard let f = X64TargetFeatures(UnsafeBufferPointer(v)),
            !f.invariantCounter || !f.deadlineTimer else { return false }
          var port = X64LocalDeadlineRegisters()
          guard !applyX64Deadline(123, features: f, vector: 64, registers: &port) else { return false }
          writeDiagnostic("TARWIN-X64-DEADLINE-REFUSED\r\n", console: console, output: output)
        #endif
        // The stage-0 primitive's fixed ABI is the older 36-word snapshot:
        // CPUID rows through leaf 0x8000000a in words 0...31 and the two VMX
        // capability words at 32/33. Tarboot admission's 44-word contract
        // widened the snapshot with CPUID leaves 7:1 and 0x24:0 at words
        // 32...39 and moved the VMX words to 40/41. Re-pack what this probe
        // can prove instead of handing admission the wrong wire format. The
        // two added rows remain zero evidence here, so the optional AVX10/APX
        // closures are never manufactured; they are not mandatory x64 boot
        // evidence.
        var widened = InlineArray<44, UInt64>(repeating: 0)
        return withUnsafeMutableBytes(of: &widened) { wideRaw in
          let wide = wideRaw.bindMemory(to: UInt64.self)
          for index in 0..<32 { wide[index] = v[index] }
          wide[40] = v[32]
          wide[41] = v[33]
          guard let admission = admitX64ProcessorEvidence(UnsafeBufferPointer(wide)) else { return false }
          #if TARBOOT_TEST_X64_REFUSAL
            if !admission.shadowStack { writeDiagnostic("TARWIN-X64-MISSING-SHSTK\r\n",console:console,output:output) }
            if !admission.indirectBranchTracking { writeDiagnostic("TARWIN-X64-MISSING-IBT\r\n",console:console,output:output) }
            if !admission.vectorCarrylessMultiply { writeDiagnostic("TARWIN-X64-MISSING-VPCLMULQDQ\r\n",console:console,output:output) }
            if !admission.invariantCounter { writeDiagnostic("TARWIN-X64-MISSING-INVTSC\r\n",console:console,output:output) }
            if !admission.deadlineTimer { writeDiagnostic("TARWIN-X64-MISSING-TSC-DEADLINE\r\n",console:console,output:output) }
            if !admission.supervisorMemoryProtections { writeDiagnostic("TARWIN-X64-MISSING-SUPERVISOR-PROTECTIONS\r\n",console:console,output:output) }
            if !admission.virtualization { writeDiagnostic("TARWIN-X64-MISSING-VIRTUALIZATION\r\n",console:console,output:output) }
            if !admission.mandatory { writeDiagnostic("TARWIN-B0004\r\n",console:console,output:output) }
            return admission.mandatory
          #else
          if !admission.mandatory { writeDiagnostic("TARWIN-B0004\r\n",console:console,output:output) }
          return admission.mandatory
          #endif
        }
      #else
        guard v[0] == 0, v[1] >= 2, v[8] == 0, v[9] != 0 else { return false }
        writeDiagnostic("TARWIN-CPU-SBI-SNAPSHOT\r\n", console: console, output: output)
        return true  // SBI BASE and TIME only; not rv64.base admission
      #endif
    }
  }
#endif
