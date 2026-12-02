import Tarboot
import Testing

#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
  private typealias MapFunction =
    @convention(c) (
      UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer, UnsafeMutablePointer<UInt>,
      UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
    ) -> UInt
  private typealias ExitFunction = @convention(c) (UnsafeRawPointer, UInt) -> UInt
  private typealias Allocate =
    @convention(c) (UInt32, UInt32, UInt, UnsafeMutablePointer<UInt64>) -> UInt
  private typealias Release = @convention(c) (UInt64, UInt) -> UInt
  private struct Trace {
    var calls = 0
    var expectedKey: UInt = 1
    let invalidUntil: Int
    let otherError: Bool
  }

  func header(_ bytes: UnsafeMutableRawBufferPointer, _ signature: UInt64) {
    bytes.storeBytes(of: signature, as: UInt64.self)
    bytes.storeBytes(of: UInt32(bytes.count), toByteOffset: 12, as: UInt32.self)
    var crc = UInt32.max
    for b in bytes {
      crc ^= UInt32(b)
      for _ in 0..<8 { crc = crc & 1 == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1 }
    }
    bytes.storeBytes(of: ~crc, toByteOffset: 16, as: UInt32.self)
  }

  @Test func coldWorkspaceRequiresActualExitAndReservedWriteBackExtent() {
    let allocate: Allocate = { method, type, count, address in
      guard method == 0, type == 2, count == 2 else { return 1 }
      address.pointee = 0x80000
      return 0
    }
    let map: MapFunction = { size, _, key, stride, version in
      size.pointee = 40; key.pointee = 7; stride.pointee = 40; version.pointee = 1
      return 0
    }
    let exit: ExitFunction = { image, key in
      key == 7 ? image.load(as: UInt.self) : 1
    }
    let release: Release = { _, _ in 0 }
    var boot = [UInt64](repeating: 0, count: 30)
    var system = [UInt64](repeating: 0, count: 15)
    boot.withUnsafeMutableBytes { services in
      services.storeBytes(of: allocate, toByteOffset: 40, as: Allocate.self)
      services.storeBytes(of: release, toByteOffset: 48, as: Release.self)
      services.storeBytes(of: map, toByteOffset: 56, as: MapFunction.self)
      services.storeBytes(of: exit, toByteOffset: 232, as: ExitFunction.self)
      header(services, 0x5652_4553_544f_4f42)
      system.withUnsafeMutableBytes { st in
        st.storeBytes(of: services.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
        header(st, 0x5453_5953_2049_4249)
        for (type, pages, attributes, status, ok): (UInt64, UInt64, UInt64, UInt, Bool) in [
          (2, 2, 8, 0, true), (7, 2, 8, 0, false), (2, 1, 8, 0, false),
          (2, 2, 0, 0, false), (2, 2, 8, 1, false),
        ] {
          var image = status, bytes = [type, 0x80000, 0, pages, attributes]
          var regions = [FirmwareRegion.empty]
          withUnsafePointer(to: &image) { image in
            bytes.withUnsafeMutableBytes { raw in
              regions.withUnsafeMutableBufferPointer { view in
                guard let fw = FirmwareBootServices(image: image, system: st.baseAddress!) else {
                  Issue.record("invalid test firmware"); return
                }
                if let work = fw.finishForColdBoot(map: raw, into: &view) {
                  #expect(ok && work.table == 0x80000 && work.regions == 1)
                } else { #expect(!ok) }
              }
            }
          }
        }
      }
    }
  }

  @Test func firmwareExitRetries() {
    let map: MapFunction = { size, memory, key, stride, version in
      guard size.pointee >= 64 else { return 0x8000_0000_0000_0005 }
      // The last word belongs to this fixture and is outside its descriptor.
      let seq = memory.load(fromByteOffset: 56, as: UInt.self) + 1
      memory.storeBytes(of: seq, toByteOffset: 56, as: UInt.self)
      memory.storeBytes(of: UInt64(7), as: UInt64.self)
      memory.storeBytes(of: UInt64(seq << 12), toByteOffset: 8, as: UInt64.self)
      memory.storeBytes(of: UInt64(1), toByteOffset: 24, as: UInt64.self)
      key.pointee = seq
      size.pointee = 48
      stride.pointee = 48
      version.pointee = 1
      return 0
    }
    let exit: ExitFunction = { handle, key in
      let s = UnsafeMutableRawPointer(mutating: handle).assumingMemoryBound(to: Trace.self)
      precondition(key == s.pointee.expectedKey)
      s.pointee.expectedKey += 1
      s.pointee.calls += 1
      if s.pointee.otherError { return 0x8000_0000_0000_0007 }
      return s.pointee.calls > s.pointee.invalidUntil ? 0 : 0x8000_0000_0000_0002
    }
    var system = [UInt64](repeating: 0, count: 15)
    var boot = [UInt64](repeating: 0, count: 30)
    let allocate: Allocate = { method, type, count, base in
      precondition(method == 0 && type == 2 && count > 0)
      if count == 2 { return 0x8000_0000_0000_0009 }  // EFI_OUT_OF_RESOURCES
      base.pointee = count == 3 ? 1 : 0x80_000
      return 0
    }
    let release: Release = { base, count in
      precondition((base == 0x80_000 && count == 1) || (base == 1 && count == 3))
      return 0
    }
    boot.withUnsafeMutableBytes { services in
      services.storeBytes(of: allocate, toByteOffset: 40, as: Allocate.self)
      services.storeBytes(of: release, toByteOffset: 48, as: Release.self)
      services.storeBytes(of: map, toByteOffset: 56, as: MapFunction.self)
      services.storeBytes(of: exit, toByteOffset: 232, as: ExitFunction.self)
      header(services, 0x5652_4553_544f_4f42)
      system.withUnsafeMutableBytes { st in
        st.storeBytes(of: services.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
        header(st, 0x5453_5953_2049_4249)
        guard let fw = FirmwareBootServices(image: st.baseAddress!, system: st.baseAddress!),
          let pages = fw.reserveLoaderPages(1)
        else {
          Issue.record("could not reserve pages")
          return
        }
        #expect(pages.base == 0x80_000 && pages.length == 4096)
        let released = fw.releaseLoaderPages(consume pages)
        #expect(released)
        for count: UInt in [0, 2, 3, UInt.max] {
          if case .some = fw.reserveLoaderPages(count) { Issue.record("invalid reservation") }
        }
        for (stale, capacity, otherError, calls) in [
          (0, 64, false, 1), (1, 64, false, 2), (8, 64, false, 4), (0, 8, false, 0),
          (0, 64, true, 1),
        ] {
          var backing = [UInt64](repeating: 0, count: capacity / 8)
          var staged = [FirmwareRegion](repeating: .empty, count: 1)
          var trace = Trace(invalidUntil: stale, otherError: otherError)
          withUnsafeMutablePointer(to: &trace) { image in
            backing.withUnsafeMutableBytes { raw in
              staged.withUnsafeMutableBufferPointer { view in
                guard let fw = FirmwareBootServices(image: image, system: st.baseAddress!) else {
                  Issue.record("test tables failed header validation")
                  return
                }
                switch fw.finish(map: raw, into: &view) {
                case .preflightFailure: #expect(capacity < 64)
                case .failedAfterExitAttempt: #expect(stale >= 4 || otherError)
                case .exited(let n):
                  #expect(!otherError && capacity == 64 && stale < 4)
                  #expect(n == 1)
                  #expect(view[0].base == UInt64((stale + 1) << 12))
                }
              }
            }
          }
          #expect(trace.calls == calls)
        }
        var shared = [FirmwareRegion](repeating: .empty, count: 2)
        var trace = Trace(invalidUntil: 0, otherError: false)
        withUnsafeMutablePointer(to: &trace) { image in
          shared.withUnsafeMutableBufferPointer { view in
            let raw = UnsafeMutableRawBufferPointer(view)
            let before = Array(raw)
            guard let fw = FirmwareBootServices(image: image, system: st.baseAddress!) else {
              Issue.record("test tables failed header validation")
              return
            }
            if case .preflightFailure = fw.finish(map: raw, into: &view) {} else {
              Issue.record("aliased firmware buffers were accepted")
            }
            #expect(Array(raw) == before)
          }
        }
        #expect(trace.calls == 0)
        st[119] ^= 1
        #expect(
          !FirmwareBootServices.valid(
            st.baseAddress!, signature: 0x5453_5953_2049_4249, minimum: 120))
      }
    }
  }
#endif

#if arch(arm64) || (arch(x86_64) && TARBOOT_EFI_PE_COFF)
  private typealias ConsoleOutput = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt16>) -> UInt

  /// Build minimal valid firmware tables, optionally with a text console whose
  /// OutputString appends what it is given after its two protocol words.
  private func withConsoleFirmware(
    console: Bool, status: UInt = 0, _ body: (borrowing FirmwareBootServices) -> Void
  ) -> [UInt16] {
    let map: MapFunction = { _, _, _, _, _ in 1 }
    let exit: ExitFunction = { _, _ in 1 }
    let output: ConsoleOutput = { this, text in
      let state = UnsafeMutableRawPointer(mutating: this)
      var used = state.load(fromByteOffset: 24, as: Int.self)
      var index = 0
      while text[index] != 0, used < 64 {
        state.storeBytes(of: text[index], toByteOffset: 32 + used * 2, as: UInt16.self)
        used += 1
        index += 1
      }
      state.storeBytes(of: used, toByteOffset: 24, as: Int.self)
      return state.load(fromByteOffset: 16, as: UInt.self)
    }
    var boot = [UInt64](repeating: 0, count: 30)
    var system = [UInt64](repeating: 0, count: 15)
    // Words: reset, OutputString, status to return, units used, then text.
    var device = [UInt64](repeating: 0, count: 4 + 16)
    var image: UInt = 0
    device.withUnsafeMutableBytes { protocolBytes in
      protocolBytes.storeBytes(of: output, toByteOffset: 8, as: ConsoleOutput.self)
      protocolBytes.storeBytes(of: status, toByteOffset: 16, as: UInt.self)
      boot.withUnsafeMutableBytes { services in
        services.storeBytes(of: map, toByteOffset: 56, as: MapFunction.self)
        services.storeBytes(of: exit, toByteOffset: 232, as: ExitFunction.self)
        header(services, 0x5652_4553_544f_4f42)
        system.withUnsafeMutableBytes { st in
          if console {
            st.storeBytes(
              of: protocolBytes.baseAddress!, toByteOffset: 64, as: UnsafeMutableRawPointer.self)
          }
          st.storeBytes(
            of: services.baseAddress!, toByteOffset: 96, as: UnsafeMutableRawPointer.self)
          header(st, 0x5453_5953_2049_4249)
          withUnsafePointer(to: &image) { handle in
            guard let fw = FirmwareBootServices(image: handle, system: st.baseAddress!) else {
              Issue.record("invalid test firmware")
              return
            }
            body(fw)
          }
        }
      }
    }
    return device.withUnsafeBytes { bytes in
      let used = bytes.load(fromByteOffset: 24, as: Int.self)
      return (0..<used).map { bytes.load(fromByteOffset: 32 + $0 * 2, as: UInt16.self) }
    }
  }

  @Test func bootDiagnosticReachesTheFirmwareConsoleAsItsOwnLine() {
    for diagnostic: BootDiagnostic in [
      .bootSetSignatureInvalid, .bootSetBelowRollbackFloor, .slotTriesExhausted,
      .mandatoryHardwareMissing,
    ] {
      var expected = [UInt16](repeating: 0, count: bootDiagnosticLineUnits)
      let count = expected.withUnsafeMutableBufferPointer { writeBootDiagnostic(diagnostic, into: $0) }
      let printed = withConsoleFirmware(console: true) { fw in
        let reported = fw.report(diagnostic)
        #expect(reported)
      }
      // Exactly the diagnostic's line reaches firmware, without its terminator.
      #expect(count.map { Array(expected[..<($0 - 1)]) } == printed)
    }
  }

  @Test func bootDiagnosticReportIsHonestAboutAnAbsentOrFailingConsole() {
    let headless = withConsoleFirmware(console: false) { fw in
      let reported = fw.report(.mandatoryHardwareMissing)
      #expect(!reported)
    }
    #expect(headless.isEmpty)
    _ = withConsoleFirmware(console: true, status: 0x8000_0000_0000_0007) { fw in
      let reported = fw.report(.bootSetSignatureInvalid)
      #expect(!reported)
    }
  }
#endif
