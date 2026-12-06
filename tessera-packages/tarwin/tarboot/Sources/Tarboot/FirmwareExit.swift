import KCore

public enum FirmwareExit {
  /// No exit call was made; the caller may still use normal firmware services.
  case preflightFailure
  /// Firmware may have partially shut down; never return to its boot manager or console.
  case failedAfterExitAttempt
  /// Only the validated prefix is published. No boot services or console remain callable.
  case exited(regions: Int)
}

/// EFIAPI on 64-bit Arm and RISC-V uses the target C PCS. Do not call EFIAPI with
/// the SysV x64 ABI: the x64 loader must itself be built for the Microsoft x64 ABI.
#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))

  typealias LocateHandles = @convention(c) (
    UInt32, UnsafeRawPointer, UnsafeRawPointer?, UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer?
  ) -> UInt

  private struct MappedBytes: ByteSource {
    var base: UnsafeRawPointer
    var size: UInt64
    func byteCount() -> UInt64 { size }
    func byteAt(_ offset: UInt64) -> UInt8 {
      precondition(offset < size)
      // The constructor borrows immutable live firmware or loader storage of this extent.
      return base.load(fromByteOffset: Int(offset), as: UInt8.self)
    }
  }

  public struct FirmwareBootServices: ~Copyable {
    private typealias Allocate =
      @convention(c) (UInt32, UInt32, UInt, UnsafeMutablePointer<UInt64>) -> UInt
    private typealias Release = @convention(c) (UInt64, UInt) -> UInt
    private typealias GetMap =
      @convention(c) (
        UnsafeMutablePointer<UInt>, UnsafeMutableRawPointer,
        UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt>, UnsafeMutablePointer<UInt32>
      ) -> UInt
    private typealias Exit = @convention(c) (UnsafeRawPointer, UInt) -> UInt
    private let image: UnsafeRawPointer
    private let system: UnsafeRawPointer
    private let protocolFor: HandleProtocol?
    private let locate: LocateProtocol?
    private let handles: LocateHandles?
    private enum Measurement { case notAttempted, stopped, complete, captured }
    private var measurement: Measurement = .notAttempted
    private var capturedLogBase: UInt64 = 0
    private var capturedLogLength: UInt64 = 0
    private let allocate: Allocate?
    private let release: Release?
    private let getMap: GetMap
    private let exitBoot: Exit

    /// The EFI entry's system pointer and its nested tables are trusted firmware-mapped
    /// storage, not addresses parsed from a boot set. The caller owns the image handle.
    /// Never retain this view across a successful or partial ExitBootServices.
    @unsafe public init?(image: UnsafeRawPointer, system: UnsafeRawPointer) {
      guard Self.valid(system, signature: 0x5453_5953_2049_4249, minimum: 120),
        let boot = system.load(fromByteOffset: 96, as: UnsafeRawPointer?.self),
        Self.valid(boot, signature: 0x5652_4553_544f_4f42, minimum: 240),
        let map = boot.load(fromByteOffset: 56, as: GetMap?.self),
        let exit = boot.load(fromByteOffset: 232, as: Exit?.self)
      else { return nil }
      self.image = image
      self.system = system
      self.protocolFor = boot.load(fromByteOffset: 152, as: HandleProtocol?.self)
      self.handles = boot.load(fromByteOffset: 176, as: LocateHandles?.self)
      self.locate =
        boot.load(fromByteOffset: 12, as: UInt32.self) >= 328
        ? boot.load(fromByteOffset: 320, as: LocateProtocol?.self) : nil
      self.allocate = boot.load(fromByteOffset: 40, as: Allocate?.self)
      self.release = boot.load(fromByteOffset: 48, as: Release?.self)
      self.getMap = map
      self.exitBoot = exit
    }

    public struct LoaderPages: ~Copyable {
      public let base: UInt64
      public let count: UInt
      public var length: UInt64 { UInt64(count) * 4096 }
      fileprivate init(base: UInt64, count: UInt) {
        self.base = base
        self.count = count
      }
    }

    /// Work storage, not evidence that DMA has been stopped. Only the EFI
    /// instance that reserved it can finish boot services and publish it.
    public struct ColdWorkspace: ~Copyable {
      public let table: UInt64
      public let regions: Int
      fileprivate init(_ base: UInt64, _ count: Int) { table = base; regions = count }
    }

    /// For the W1 kernel handoff both pinned fence pages have fixed offsets
    /// from x0, outside the published map. Never release the reservation.
    @unsafe public consuming func finishForColdKernel(
      storage: borrowing LoaderPages, map: UnsafeMutableRawBufferPointer,
      into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
    ) -> ColdWorkspace? {
      guard storage.count == ColdKernelLayout.pages, let layout = ColdKernelLayout(handoff: storage.base),
        case .exited(let count) = finish(map: map, into: &regions) else { return nil }
      for i in 0..<count {
        let r = regions[i]
        if r.type == 2, r.ordinaryWritableRAM, r.base <= storage.base,
          layout.end <= r.base + r.length { return ColdWorkspace(layout.table, count) }
      }
      return nil
    }

    /// Terminal, including on error after an exit attempt. Never call EFI
    /// boot services again. Keep both pages out of every subsequent allocator.
    @unsafe public consuming func finishForColdBoot(
      map: UnsafeMutableRawBufferPointer, into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
    ) -> ColdWorkspace? {
      guard let pages = reserveLoaderPages(2),
        case .exited(let count) = finish(map: map, into: &regions) else { return nil }
      for i in 0..<count {
        let r = regions[i]
        if r.type == 2, r.ordinaryWritableRAM, r.base <= pages.base,
          pages.base + pages.length <= r.base + r.length {
          return ColdWorkspace(pages.base, count)
        }
      }
      return nil
    }

    /// Physical address of the validated UEFI system table in the firmware
    /// identity map. No table pointer or boot-service method leaves this type.
    public func systemTablePhysicalAddress() -> UInt64 {
      UInt64(UInt(bitPattern: system))
    }

    /// Print a section 35 boot diagnostic on the firmware text console.
    ///
    /// Valid only while boot services are live. A machine without a text
    /// console (ConOut absent, as headless firmware may leave it) still takes
    /// the diagnostic's mandated action; the result reports only whether the
    /// line reached firmware. No other text is ever printed and no input is
    /// read: tarboot offers no shell.
    @unsafe @discardableResult
    public func report(_ diagnostic: BootDiagnostic) -> Bool {
      typealias OutputString = @convention(c) (UnsafeRawPointer, UnsafePointer<UInt16>) -> UInt
      guard let console = system.load(fromByteOffset: 64, as: UnsafeRawPointer?.self),
        let output = console.load(fromByteOffset: 8, as: OutputString?.self)
      else { return false }
      var line = InlineArray<16, UInt16>(repeating: 0)
      return withUnsafeMutableBytes(of: &line) { raw in
        let units = raw.bindMemory(to: UInt16.self)
        guard writeBootDiagnostic(diagnostic, into: units) != nil, let text = units.baseAddress
        else { return false }
        return output(console, UnsafePointer(text)) == 0
      }
    }

    /// Poll already queued console input for tarboot's recovery combination.
    /// This never waits and treats input-procedure absence as no request.
    @unsafe public func recoveryKeyRequested() -> Bool {
      pollFirmwareRecoveryKey(system: system)
    }

    /// Snapshot firmware directory entries, without following their addresses.
    @unsafe public func locateTables() -> FirmwareTableLocations? { tableLocations(system) }

    /// Take one validated firmware memory-map snapshot while boot services
    /// remain live. The output is immutable evidence for preflight hardware
    /// admission; it is not ownership of the memory it describes and is not a
    /// key for `ExitBootServices`.
    @unsafe public func memoryMapSnapshot(
      map: UnsafeMutableRawBufferPointer,
      into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
    ) -> Int? {
      snapshot(map: map, into: &regions)?.0
    }

    /// Firmware's multiprocessor service, when it has one.
    @unsafe public func processorService() -> FirmwareProcessorService? {
      // EFI_MP_SERVICES_PROTOCOL_GUID 3fdda605-a76e-4f46-ad29-12f4531b3d08.
      var guid = (UInt64(0x4f46_a76e_3fdd_a605), UInt64(0x083d_1b53_f412_29ad))
      var result: UnsafeRawPointer?
      guard let locate,
        withUnsafeBytes(of: &guid, { locate($0.baseAddress!, nil, &result) }) == 0,
        let table = result
      else { return nil }
      return FirmwareProcessorService(table: table)
    }

    #if arch(riscv64)
      @unsafe public func bootHart() -> FirmwareBootHart? {
        guard let locate else { return nil }
        return FirmwareBootHart(locate)
      }
    #endif

    /// The validated system table owns the mapped runtime-services pointer.
    /// Use it only in the pre-exit physical addressing mode; retain no method.
    @unsafe public func firmwareBootMode() -> FirmwareBootMode? {
      guard let runtime = system.load(fromByteOffset:88,as:UnsafeRawPointer?.self),
        Self.valid(runtime,signature:0x5652_4553_544e_5552,minimum:80),
        let get = runtime.load(fromByteOffset:72,as:GetVariable?.self) else { return nil }
      return bootMode(revision:system.load(fromByteOffset:8,as:UInt32.self), get:get)
    }

    /// Fill the dedicated 64-byte TBIB field from the machine's TPM. The
    /// output and `scratch` must be disjoint from captured log storage;
    /// `scratch` remains part of this compatibility interface but the TPM
    /// transport uses fixed internal command storage, not firmware RNG
    /// handle discovery. Firmware failures clear output.
    @unsafe public func readBootSeed(
      into bytes: UnsafeMutableRawBufferPointer, scratch: UnsafeMutableRawBufferPointer
    ) -> Bool {
      guard measurement != .captured
        || (disjointFirmwareStorage(capturedLogBase, capturedLogLength, UnsafeRawPointer(bytes.baseAddress), bytes.count)
          && disjointFirmwareStorage(capturedLogBase, capturedLogLength,
            UnsafeRawPointer(scratch.baseAddress), scratch.count)) else { return false }
      guard let locate, let tcg = FirmwareTCG.open(locate)
      else {
        bytes.initializeMemory(as: UInt8.self, repeating: 0)
        return false
      }
      return tcg.readEntropy64(into: bytes)
    }

    /// Index and SHA-256 Name digest are trusted installation policy, never
    /// archive or ESP input. Missing counters never imply a zero floor.
    @available(macOS 26, *)
    @unsafe public func securityVersionFloor(
      index: UInt32, name: UnsafeRawBufferPointer, writer: TPMCounterWriter = .platformHierarchy
    ) -> UInt64? {
      guard let locate, let tcg = FirmwareTCG.open(locate) else { return nil }
      return tcg.securityFloor(index: index, name: name, writer: writer)
    }

    /// Write-lock an `indexUntilLocked` counter until the TPM restarts, so
    /// only the loader of each boot can raise it. Use before firmware exit.
    @available(macOS 26, *)
    @unsafe public func lockSecurityVersionFloor(index: UInt32, name: UnsafeRawBufferPointer)
      -> Bool
    {
      guard let locate, let tcg = FirmwareTCG.open(locate) else { return false }
      return tcg.lockFloor(index: index, name: name)
    }

    /// Advance only for the independently authenticated, confirmed boot set.
    /// Confirmation must apply to those exact bytes, not an earlier occupant
    /// of the slot.
    /// Use before firmware exit while the TPM and its complete transport path
    /// are protected and exclusively held. A false result after a command may
    /// mean the counter advanced; reread and reauthorize before retrying.
    @available(macOS 26, *)
    @unsafe public func advanceConfirmedSecurityFloor(
      slot: SlotState, authenticated: Bool, version: UInt64, index: UInt32,
      name: UnsafeRawBufferPointer, platformAuthorization: UnsafeRawBufferPointer,
      incrementBudget: UInt64, writer: TPMCounterWriter = .platformHierarchy
    ) -> Bool {
      guard slot.confirmed, slot.tries <= 3, authenticated,
        let locate, let tcg = FirmwareTCG.open(locate) else { return false }
      return tcg.advanceConfirmedFloor(
        slot: slot, authenticated: authenticated, version: version, index: index,
        name: name, authorization: platformAuthorization, budget: incrementBudget,
        writer: writer)
    }

    /// Prove that this machine's protected TCG transport and TPM-capability
    /// evidence answer before platform admission.
    ///
    /// This is the UEFI root-of-trust row of section 5.2, deliberately separate
    /// from the rollback counter and protected-slot objects that the same root
    /// must also provide. A machine with a working TPM but missing or wrongly
    /// provisioned slot storage must therefore refuse as missing sealed storage,
    /// not as though it had no protected root at all.
    @available(macOS 26, *)
    @unsafe public func protectedRootOfTrustEvidence() -> Bool {
      guard let locate else { return false }
      return FirmwareTCG.open(locate) != nil
    }

    /// Prove that the exact pinned protected-slot object answers a complete
    /// authorized read before platform admission.
    ///
    /// Section 5.2's sealed-storage row is evidence about the object tarboot
    /// will use, not merely about a TPM transport that started. The read is
    /// non-mutating and happens while boot services and the protected TPM
    /// transport are live. It intentionally does not require the bytes to be a
    /// valid selection state: malformed state is the later protected-slot
    /// refusal, while this admission row establishes that sealed storage itself
    /// exists and answers under the provisioned authorization.
    @available(macOS 26, *)
    @unsafe public func protectedSlotStorageEvidence(
      index: UInt32, name: UnsafeRawBufferPointer, authorization: UnsafeRawBufferPointer
    ) -> Bool {
      guard let locate, let tcg = FirmwareTCG.open(locate),
        var backend = FirmwareProtectedSlotStore(
          tcg: tcg, index: index, name: name, authorization: authorization)
      else { return false }
      var sample = InlineArray<16, UInt8>(repeating: 0)
      return backend.read(into: &sample)
    }

    /// Open the provisioned TPM protected-slot variable as canonical typed
    /// slot state. `index`, its public-area `name` and authorization are
    /// installation policy, never boot-set input. Use the returned store only
    /// before the first ExitBootServices attempt. It copies the authorization
    /// bytes; erase the caller's originals when appropriate.
    @available(macOS 26, *)
    @unsafe public func protectedSlotStore(
      index: UInt32, name: UnsafeRawBufferPointer, authorization: UnsafeRawBufferPointer
    ) -> EncodedProtectedSlotStore<FirmwareProtectedSlotStore>? {
      guard let locate, let tcg = FirmwareTCG.open(locate),
        let backend = FirmwareProtectedSlotStore(
          tcg: tcg, index: index, name: name, authorization: authorization)
      else { return nil }
      return EncodedProtectedSlotStore(backend: backend)
    }

    public struct Placement: ~Copyable {
      public let virtual: UInt64
      public let pages: LoaderPages

      public consuming func takePages() -> LoaderPages { pages }
    }

    /// Choose separate virtual/physical positions with fresh conditioned
    /// TPM-entropy words. The entropy sample is separate from the TBIB boot
    /// seed and raw output is never used directly as a placement word. The
    /// TPM is section 5.2's accepted entropy evidence here; firmware RNG
    /// protocol output is not accepted because the protocol does not prove
    /// the provenance of its source. This acquires only uninitialized data
    /// pages. It neither establishes a
    /// page-table mapping nor grants authority to relocate or execute an image.
    @unsafe public func reserveImage(count: UInt, alignment: UInt64, positions: KernelPositions,
      map: UnsafeMutableRawBufferPointer, into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
    ) -> Placement? {
      guard count > 0, count <= UInt.max >> 12, let allocate, let release,
        validMapBuffers(map: map, regions: UnsafeBufferPointer(regions))
      else { return nil }
      var entropy = InlineArray<64, UInt8>(repeating: 0)
      let seeded = withUnsafeMutableBytes(of: &entropy) {
        if let locate, let tcg = FirmwareTCG.open(locate) {
          return tcg.readEntropy64(into: $0)
        }
        return false
      }
      guard seeded else {
        for i in 0..<64 { entropy[i] = 0 }
        return nil
      }
      guard var randomness = withUnsafeBytes(of: &entropy, {
        BootPlacementRandomness(seed: $0)
      }) else {
        for i in 0..<64 { entropy[i] = 0 }
        return nil
      }
      for i in 0..<64 { entropy[i] = 0 }
      defer { randomness.erase() }
      let bytes = UInt64(count) << 12
      guard let va = positions.base(bytes: bytes, alignment: alignment, word: randomness.word())
      else { return nil }
      for _ in 0..<8 {
        let sample = randomness.word()
        guard let (n, _) = snapshot(map: map, into: &regions) else { return nil }
        guard let base = physicalBase(UnsafeBufferPointer(rebasing: regions[..<n]), bytes: bytes,
          alignment: alignment, word: sample) else { continue }
        var actual = base
        let status = allocate(2, 2, count, &actual) // AllocateAddress, EfiLoaderData
        if status == 0x8000_0000_0000_000e { continue } // EFI_NOT_FOUND: stale candidate
        guard status == 0 else { return nil }
        guard actual == base else {
          _ = release(actual, count)
          return nil
        }
        return Placement(virtual: va, pages: LoaderPages(base: actual, count: count))
      }
      return nil
    }

    /// The panic record region of this machine, held for this boot.
    public struct PanicRecordPages {
      public let region: KernelPhysicalAllocation
      /// The region's address when the previous kernel left a committed
      /// record in it, zero otherwise: offset 208 of the boot information
      /// block.
      public let previousRecord: UInt64
    }

    /// Claim the machine's panic record region (sections 6.6 and 28.4,
    /// decision BO-081).
    ///
    /// The region's address is remembered in a non-volatile variable only
    /// boot services can reach. When the remembered pages can be claimed
    /// again they are the region the previous kernel wrote to, and are left
    /// as they are. Otherwise a new region is claimed, cleared and
    /// remembered. Nil when the machine offers neither: the kernel is then
    /// told of no region. Call before any other loader allocation, so
    /// nothing of this boot is put where the previous record lies.
    @unsafe public func reservePanicRecord(
      map: UnsafeMutableRawBufferPointer,
      into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
    ) -> PanicRecordPages? {
      typealias SetVariable =
        @convention(c) (
          UnsafePointer<UInt16>, UnsafeRawPointer, UInt32, UInt, UnsafeRawPointer
        ) -> UInt
      guard let allocate, let release,
        let runtime = system.load(fromByteOffset: 88, as: UnsafeRawPointer?.self),
        Self.valid(runtime, signature: 0x5652_4553_544e_5552, minimum: 96),
        let get = runtime.load(fromByteOffset: 72, as: GetVariable?.self),
        let set = runtime.load(fromByteOffset: 88, as: SetVariable?.self)
      else { return nil }
      let count = UInt(uefiPanicRecordBytes >> 12)
      // "TarwinPanicRecord" under tarboot's own vendor GUID
      // 3c6d2f0e-9a41-4d6b-b7c5-54617277696e.
      var name = InlineArray<18, UInt16>(repeating: 0)
      let text: StaticString = "TarwinPanicRecord"
      for i in 0..<text.utf8CodeUnitCount { name[i] = UInt16(text.utf8Start[i]) }
      var vendor = (UInt64(0x4d6b_9a41_3c6d_2f0e), UInt64(0x6e69_7772_6154_c5b7))
      var value: UInt64 = 0
      var attributes: UInt32 = 0
      var size: UInt = 8
      let status = withUnsafeBytes(of: &name) { units in
        withUnsafeBytes(of: &vendor) { guid in
          get(
            units.baseAddress!.assumingMemoryBound(to: UInt16.self), guid.baseAddress!,
            &attributes, &size, &value)
        }
      }
      if let remembered = rememberedPanicRecordBase(
        status: status, attributes: attributes, size: size, value: value)
      {
        var actual = remembered
        if allocate(2, 2, count, &actual) == 0 {  // AllocateAddress, EfiLoaderData
          if actual == remembered,
            let first = UnsafeRawPointer(bitPattern: UInt(remembered))
          {
            return PanicRecordPages(
              region: KernelPhysicalAllocation(base: remembered, length: uefiPanicRecordBytes),
              previousRecord: previousPanicRecordAddress(
                region: remembered, firstByte: first.load(as: UInt8.self)))
          }
          _ = release(actual, count)
        }
      }
      guard let (n, _) = snapshot(map: map, into: &regions),
        let base = freshPanicRecordBase(UnsafeBufferPointer(rebasing: regions[..<n])),
        let memory = UnsafeMutableRawPointer(bitPattern: UInt(base))
      else { return nil }
      var actual = base
      guard allocate(2, 2, count, &actual) == 0 else { return nil }
      guard actual == base else {
        _ = release(actual, count)
        return nil
      }
      UnsafeMutableRawBufferPointer(start: memory, count: Int(uefiPanicRecordBytes))
        .initializeMemory(as: UInt8.self, repeating: 0)
      var stored = base
      let kept = withUnsafeBytes(of: &name) { units in
        withUnsafeBytes(of: &vendor) { guid in
          withUnsafeBytes(of: &stored) { bytes in
            set(
              units.baseAddress!.assumingMemoryBound(to: UInt16.self), guid.baseAddress!,
              uefiPanicRecordVariableAttributes, 8, bytes.baseAddress!)
          }
        }
      }
      guard kept == 0 else {
        // A region the next boot cannot find again would only lose records.
        _ = release(base, count)
        return nil
      }
      return PanicRecordPages(
        region: KernelPhysicalAllocation(base: base, length: uefiPanicRecordBytes),
        previousRecord: 0)
    }

    /// Snapshot a linear GOP mode, not authority to map the aperture.
    @unsafe public func display() -> FirmwareDisplay? {
      guard let locate else { return nil }
      return FirmwareDisplay.current(locate)
    }

    /// Measure pinned, authenticated archive and canonical config bytes before exit,
    /// then the developer-mode statement on a boot in developer mode.
    /// Does not verify their authenticity. Any failure is terminal for this boot:
    /// firmware may have extended a PCR even if it failed to log the event.
    @unsafe public mutating func measureBootSet(
      _ archive: UnsafeRawBufferPointer,
      configuration: UnsafeRawBufferPointer,
      developerMode: Bool = false
    ) -> Bool {
      guard measurement == .notAttempted else { return false }
      measurement = .stopped
      guard validFirmwareMeasurement(archive), validFirmwareMeasurement(configuration), let locate,
        let tcg = FirmwareTCG.open(locate)
      else { return false }
      guard tcg.measure(archive, pcr: 8, label: "Tarwin boot set"),
        tcg.measure(configuration, pcr: 9, label: "Tarwin boot configuration")
      else { return false }
      if developerMode {
        // Section 25.5 rule 3 (decision BO-077): the statement is its own data.
        let statement = UnsafeRawBufferPointer(
          start: developerModeMeasurementLabel.utf8Start,
          count: developerModeMeasurementLabel.utf8CodeUnitCount)
        guard tcg.measure(statement, pcr: 9, label: developerModeMeasurementLabel)
        else { return false }
      }
      measurement = .complete
      return true
    }

    /// Take an immutable copy of the primary TCG2 log after both extensions.
    /// Capture failure is terminal. The caller pins these dedicated pages
    /// disjoint from map and region scratch through exit and publication;
    /// the final table may grow until exit.
    @unsafe public mutating func captureEventLog(storage: borrowing LoaderPages,
      map: UnsafeMutableRawBufferPointer, into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
    ) -> PendingFirmwareLog? {
      guard measurement == .complete else { return nil }
      measurement = .stopped
      guard disjointFirmwareLogBuffers(
        base: storage.base, length: storage.length, map: map, regions: UnsafeBufferPointer(regions)),
        let locate, let tables = tableLocations(system), let tcg = FirmwareTCG.open(locate),
        let (base,last) = tcg.logExtent(), let (count,_) = snapshot(map:map,into:&regions),
        let result = PendingFirmwareLog(base:base,last:last,final:tables.finalEvents,
          storage:storage,regions:UnsafeBufferPointer(rebasing:regions[..<count])) else { return nil }
      measurement = .captured
      capturedLogBase = storage.base
      capturedLogLength = storage.length
      return result
    }

    /// Read and close a nonempty regular file on the original loaded image's
    /// volume before the first exit attempt. Discard all output on failure.
    /// The caller owns both buffers and must keep a successful snapshot immutable.
    @unsafe public func readBootFile(
      path: UnsafeBufferPointer<UInt16>,
      into output: UnsafeMutableRawBufferPointer
    ) -> Int? {
      guard let protocolFor else { return nil }
      return readImageFile(image, protocolFor: protocolFor, path: path, into: output)
    }

    /// Measure, reserve and read one boot object while its file handle remains
    /// open. The reserve callback normally allocates page-rounded loader memory
    /// through this same firmware instance; it owns cleanup if a later read
    /// fails and it does not itself release that allocation.
    @unsafe public func readMeasuredBootFile(
      path: UnsafeBufferPointer<UInt16>,
      reserve: (UInt64) -> UnsafeMutableRawBufferPointer?
    ) -> FirmwareFileRead? {
      guard let protocolFor else { return nil }
      return readImageFileMeasured(
        image, protocolFor: protocolFor, path: path, reserve: reserve)
    }

    /// Recovery enumeration storage, scaled to firmware's own complete handle
    /// inventory when the caller's fixed scratch is too small.
    ///
    /// The normal scan uses caller storage and allocates nothing. When that
    /// storage cannot hold the inventory, the exact UEFI sizing answer is
    /// page-rounded through the loader-page allocator and used for this scan.
    /// This keeps a large firmware handle population from becoming either an
    /// arbitrary admission ceiling or, worse, a partial scan read as proof
    /// that no recovery pair exists. Firmware that cannot establish its
    /// sizing contract fails closed. The allocation is scoped to the scan and
    /// released before the result is returned.
    func withRecoveryHandleScanStorage<R>(
      callerScratch: UnsafeMutableRawBufferPointer,
      _ body: (UnsafeMutableRawBufferPointer) -> R?
    ) -> R? {
      guard let handles,
        let required = requiredSimpleFileSystemHandleBytes(handles)
      else { return nil }
      guard required > UInt(callerScratch.count) else { return body(callerScratch) }
      guard let count = uefiWholePageCount(bytes: UInt64(required)),
        let pages = reserveLoaderPages(count), pages.length <= UInt64(Int.max),
        let base = UnsafeMutableRawPointer(bitPattern: UInt(pages.base))
      else { return nil }
      let result = body(UnsafeMutableRawBufferPointer(start: base, count: Int(pages.length)))
      _ = releaseLoaderPages(pages)
      return result
    }

    /// Read exactly the boot-set object named by an already durable protected
    /// selection. A and B come from the loaded image's volume. Recovery comes
    /// from the one distinct recovery file system, found by an exhaustive
    /// handle scan using `handleScratch` or exact scaled loader storage when
    /// that scratch is too small; zero, multiple or partial inventory is a
    /// refusal. Both scratch buffers are caller-owned fixed storage whose
    /// lifetime only needs to cover this call; the file bytes are in the
    /// returned reservation, never in either scratch buffer.
    @unsafe public func readSelectedBootFile(
      selection: ProtectedBootSelection,
      pathScratch: UnsafeMutableBufferPointer<UInt16>,
      handleScratch: UnsafeMutableRawBufferPointer,
      reserve: (UInt64) -> UnsafeMutableRawBufferPointer?
    ) -> FirmwareFileRead? {
      guard let count = writeBootSetPath(selection, into: pathScratch),
        let base = pathScratch.baseAddress, let usesRecovery = bootSetUsesRecoveryVolume(selection),
        let protocolFor
      else { return nil }
      let path = UnsafeBufferPointer(start: base, count: count)
      if usesRecovery {
        guard let handles else { return nil }
        return withRecoveryHandleScanStorage(callerScratch: handleScratch) { scanStorage in
          readRecoveryFileMeasured(
            image, protocolFor: protocolFor, handles: handles, path: path,
            scratch: scanStorage, reserve: reserve)
        }
      }
      return readMeasuredBootFile(path: path, reserve: reserve)
    }

    /// Read exactly the selected boot-set archive and the detached signature
    /// beside it as one installation pair. Normal slots use the launching
    /// volume. Recovery uses one volume only when it is the singleton complete
    /// recovery pair; partial copies or inventory uncertainty are refusals,
    /// so a signature can never be paired with an archive from another volume.
    /// The two path scratches must be disjoint fixed storage for this call.
    @unsafe public func readSelectedBootSetPair(
      selection: ProtectedBootSelection,
      archivePathScratch: UnsafeMutableBufferPointer<UInt16>,
      signaturePathScratch: UnsafeMutableBufferPointer<UInt16>,
      handleScratch: UnsafeMutableRawBufferPointer,
      reserveArchive: (UInt64) -> UnsafeMutableRawBufferPointer?,
      reserveSignature: (UInt64) -> UnsafeMutableRawBufferPointer?
    ) -> (archive: FirmwareFileRead, signature: FirmwareFileRead)? {
      guard let archiveCount = writeBootSetPath(selection, into: archivePathScratch),
        let signatureCount = writeBootSetSignaturePath(selection, into: signaturePathScratch),
        let archiveBase = archivePathScratch.baseAddress,
        let signatureBase = signaturePathScratch.baseAddress,
        let archivePathBytes = relocationExtent(
          UnsafeRawPointer(archiveBase), archiveCount * MemoryLayout<UInt16>.stride),
        let signaturePathBytes = relocationExtent(
          UnsafeRawPointer(signatureBase), signatureCount * MemoryLayout<UInt16>.stride),
        !archivePathBytes.overlaps(signaturePathBytes),
        let usesRecovery = bootSetUsesRecoveryVolume(selection),
        let protocolFor
      else { return nil }
      let archivePath = UnsafeBufferPointer(start: archiveBase, count: archiveCount)
      let signaturePath = UnsafeBufferPointer(start: signatureBase, count: signatureCount)
      if usesRecovery {
        guard let handles else { return nil }
        return withRecoveryHandleScanStorage(callerScratch: handleScratch) { scanStorage in
          readRecoveryBootSetPairMeasured(
            image, protocolFor: protocolFor, handles: handles,
            archivePath: archivePath, signaturePath: signaturePath,
            scratch: scanStorage,
            reserveArchive: reserveArchive, reserveSignature: reserveSignature)
        }
      }
      guard let archive = readMeasuredBootFile(path: archivePath, reserve: reserveArchive),
        let signature = readMeasuredBootFile(path: signaturePath, reserve: reserveSignature)
      else { return nil }
      return (archive: archive, signature: signature)
    }

    /// Reserve a private EfiLoaderData extent while boot services are live.
    /// Holding this reservation, not seeing loader data in a descriptor, confers ownership.
    public func reserveLoaderPages(_ count: UInt) -> LoaderPages? {
      guard count > 0, count <= UInt.max >> 12, let allocate, let release else { return nil }
      var address: UInt64 = 0
      guard allocate(0, 2, count, &address) == 0 else { return nil }
      guard address != 0, address & 4095 == 0, validExtent(address, length: UInt64(count) << 12)
      else {
        _ = release(address, count)
        return nil
      }
      return LoaderPages(base: address, count: count)
    }

    /// Reserve private pages that lie wholly below `limit`, as EfiLoaderCode
    /// when `executable` (firmware may map loader data no-execute) and as
    /// EfiLoaderData otherwise. For memory a processor has to reach while it
    /// can address only part of the machine.
    public func reserveLoaderPages(_ count: UInt, below limit: UInt64, executable: Bool)
      -> LoaderPages?
    {
      guard count > 0, count <= UInt.max >> 12, limit > 0, let allocate, let release
      else { return nil }
      // AllocateMaxAddress takes the highest acceptable last byte.
      var address = limit - 1
      guard allocate(1, executable ? 1 : 2, count, &address) == 0 else { return nil }
      let length = UInt64(count) << 12
      guard address != 0, address & 4095 == 0, validExtent(address, length: length),
        address <= limit, length <= limit - address
      else {
        _ = release(address, count)
        return nil
      }
      return LoaderPages(base: address, count: count)
    }

    /// Only before the first exit attempt, using the same firmware instance.
    public func releaseLoaderPages(_ pages: consuming LoaderPages) -> Bool {
      guard let release else { return false }
      return release(pages.base, pages.count) == 0
    }

    /// Firmware guarantees a mapped EFI_TABLE_HEADER prefix. Cap its declared extent
    /// before checking CRC; this detects table corruption, not untrusted pointers.
    @unsafe public static func valid(_ p: UnsafeRawPointer, signature: UInt64, minimum: UInt64)
      -> Bool
    {
      let size = UInt64(p.load(fromByteOffset: 12, as: UInt32.self))
      return size <= 4096
        && validFirmwareTable(
          MappedBytes(base: p, size: size),
          signature: signature, minimumSize: minimum)
    }

    /// Both buffers are disjoint, exclusively owned, preallocated loader memory. Acquire, validate,
    /// and exit with the same key without logging, allocating or invoking other services.
    @unsafe public consuming func finish(
      map: UnsafeMutableRawBufferPointer,
      into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>
    ) -> FirmwareExit {
      guard measurement != .stopped else { return .preflightFailure }
      var attempted = false
      for _ in 0..<4 {
        guard let (count, key) = snapshot(map: map, into: &regions)
        else { return attempted ? .failedAfterExitAttempt : .preflightFailure }
        let status = exitBoot(image, key)
        if status == 0 { return .exited(regions: count) }
        attempted = true
        if status != 0x8000_0000_0000_0002 { return .failedAfterExitAttempt }
      }
      return .failedAfterExitAttempt
    }

    private func validMapBuffers(
      map: UnsafeMutableRawBufferPointer, regions: UnsafeBufferPointer<FirmwareRegion>
    ) -> Bool {
      guard let p = map.baseAddress, UInt(bitPattern: p) & 7 == 0, map.count >= 40,
        let regionBase = regions.baseAddress, regions.count > 0,
        regions.count <= Int.max / MemoryLayout<FirmwareRegion>.stride
      else { return false }
      let mapStart = UInt(bitPattern: p)
      let regionStart = UInt(bitPattern: regionBase)
      let mapSize = UInt(map.count)
      let regionSize = UInt(regions.count * MemoryLayout<FirmwareRegion>.stride)
      return mapSize <= UInt.max - mapStart && regionSize <= UInt.max - regionStart
        && (mapStart + mapSize <= regionStart || regionStart + regionSize <= mapStart)
        && (measurement != .captured || disjointFirmwareLogBuffers(
          base: capturedLogBase, length: capturedLogLength, map: map, regions: regions))
    }

    private func snapshot(map: UnsafeMutableRawBufferPointer,
      into regions: inout UnsafeMutableBufferPointer<FirmwareRegion>) -> (Int, UInt)? {
      guard validMapBuffers(map: map, regions: UnsafeBufferPointer(regions)),
        let p = map.baseAddress
      else { return nil }
      var size = UInt(map.count)
      var key: UInt = 0
      var stride: UInt = 0
      var version: UInt32 = 0
      guard getMap(&size, p, &key, &stride, &version) == 0, size <= UInt(map.count),
        let n = stageFirmwareMap(MappedBytes(base: UnsafeRawPointer(p), size: UInt64(size)),
          stride: UInt64(stride), version: version, into: &regions) else { return nil }
      return (n, key)
    }
  }
#endif
