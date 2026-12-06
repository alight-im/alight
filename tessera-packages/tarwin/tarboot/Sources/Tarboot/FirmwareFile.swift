#if arch(arm64) || arch(riscv64) || (arch(x86_64) && (os(Windows) || TARBOOT_EFI_PE_COFF))
  typealias HandleProtocol =
    @convention(c) (
      UnsafeRawPointer, UnsafeRawPointer,
      UnsafeMutablePointer<UnsafeRawPointer?>
    ) -> UInt
  private typealias OpenVolume =
    @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UnsafeRawPointer?>) -> UInt
  private typealias OpenFile =
    @convention(c) (
      UnsafeRawPointer, UnsafeMutablePointer<UnsafeRawPointer?>,
      UnsafePointer<UInt16>, UInt64, UInt64
    ) -> UInt
  private typealias CloseFile = @convention(c) (UnsafeRawPointer) -> UInt
  private typealias Position = @convention(c) (UnsafeRawPointer, UInt64) -> UInt
  private typealias Tell = @convention(c) (UnsafeRawPointer, UnsafeMutablePointer<UInt64>) -> UInt
  private typealias Read =
    @convention(c) (
      UnsafeRawPointer, UnsafeMutablePointer<UInt>,
      UnsafeMutableRawPointer
    ) -> UInt

  // Boot policy supplies an absolute, terminated path on the image's own volume.
  // Reject aliases for the root/parent/current directory; never search other devices.
  func absoluteFilePath(_ path: UnsafeBufferPointer<UInt16>) -> Bool {
    guard path.count >= 3, path.count <= Int.max / MemoryLayout<UInt16>.stride,
      let base = path.baseAddress,
      UInt(path.count * MemoryLayout<UInt16>.stride) <= UInt.max - UInt(bitPattern: base),
      path[0] == 92, path[path.count - 1] == 0 else { return false }
    var start = 1
    for i in 1..<path.count {
      let ch = path[i]
      if ch == 0 && i != path.count - 1 { return false }
      if ch == 47 || ch == 58 { return false }
      if ch == 0 || ch == 92 {
        let n = i - start
        if n == 0 || (path[start] == 46 && (n == 1 || (n == 2 && path[start + 1] == 46))) {
          return false
        }
        start = i + 1
      }
    }
    return true
  }

  private func validFileOutput(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
    guard !bytes.isEmpty, let base = bytes.baseAddress else { return false }
    return UInt(bytes.count) <= UInt.max - UInt(bitPattern: base)
  }

  private func lookup(
    _ protocolFor: HandleProtocol, _ handle: UnsafeRawPointer, _ lo: UInt64, _ hi: UInt64
  ) -> UnsafeRawPointer? {
    var guid = (lo.littleEndian, hi.littleEndian)
    var result: UnsafeRawPointer?
    let status = withUnsafeBytes(of: &guid) { protocolFor(handle, $0.baseAddress!, &result) }
    return status == 0 ? result : nil
  }

  private func loadedImageDevice(
    _ image: UnsafeRawPointer, protocolFor: HandleProtocol
  ) -> UnsafeRawPointer? {
    guard let loaded = lookup(protocolFor, image, 0x11d2_9562_5b1b_31a1, 0x3b72_69c9_a000_3f8e),
      loaded.load(as: UInt32.self) >= 0x1000
    else { return nil }
    return loaded.load(fromByteOffset: 24, as: UnsafeRawPointer?.self)
  }

  private func simpleFileSystem(
    on device: UnsafeRawPointer, protocolFor: HandleProtocol
  ) -> UnsafeRawPointer? {
    guard let fs = lookup(protocolFor, device, 0x11d2_6459_964e_5b22, 0x3b72_69c9_a000_398e),
      fs.load(as: UInt64.self) >= 0x10000
    else { return nil }
    return fs
  }

  public struct FirmwareFileRead {
    public let storage: UnsafeMutableRawBufferPointer
    public let bytes: Int
  }

  /// EFI_BUFFER_TOO_SMALL on the 64-bit UEFI targets tarboot supports.
  private let efiBufferTooSmall: UInt = 0x8000_0000_0000_0005

  /// EFI_SIMPLE_FILE_SYSTEM_PROTOCOL_GUID in UEFI's mixed-endian memory form.
  private func simpleFileSystemGUID() -> (UInt64, UInt64) {
    (UInt64(0x11d2_6459_964e_5b22).littleEndian, UInt64(0x3b72_69c9_a000_398e).littleEndian)
  }

  /// The complete byte count firmware requires for the simple-file-system
  /// handle inventory, or nil when firmware cannot establish that inventory.
  ///
  /// UEFI's sizing contract is part of the enumeration evidence: passing zero
  /// length must produce either EFI_BUFFER_TOO_SMALL and the required byte
  /// count or, for a genuinely empty inventory, success with a zero count.
  /// The canonical nil buffer makes an implementation write in the sizing
  /// call impossible by construction.
  func requiredSimpleFileSystemHandleBytes(_ handles: LocateHandles) -> UInt? {
    var guid = simpleFileSystemGUID()
    var length: UInt = 0
    return withUnsafeBytes(of: &guid) { bytes in
      let status = handles(2, bytes.baseAddress!, nil, &length, nil)
      if status == 0, length == 0 { return 0 }
      guard status == efiBufferTooSmall, length > 0,
        length % UInt(MemoryLayout<UInt>.stride) == 0
      else { return nil }
      return length
    }
  }

  // All function tables here are supplied by the active EFI firmware. The file
  // and root handles cannot outlive the closure; this shared open/close shape
  // keeps a size query and the subsequent read inside one file lifetime.
  private func withVolumeFile<T>(
    _ fs: UnsafeRawPointer, path: UnsafeBufferPointer<UInt16>,
    _ body: (UnsafeRawPointer) -> T?
  ) -> T? {
    guard absoluteFilePath(path), let filename = path.baseAddress,
      let volume = fs.load(fromByteOffset: 8, as: OpenVolume?.self)
    else { return nil }
    var root: UnsafeRawPointer?
    guard volume(fs, &root) == 0, let root,
      root.load(as: UInt64.self) >= 0x10000,
      let closeRoot = root.load(fromByteOffset: 16, as: CloseFile?.self),
      let open = root.load(fromByteOffset: 8, as: OpenFile?.self)
    else { return nil }
    var file: UnsafeRawPointer?
    guard open(root, &file, filename, 1, 0) == 0, let file else {
      _ = closeRoot(root)
      return nil
    }
    let result = body(file)
    var fileClosed = false
    if let close = file.load(fromByteOffset: 16, as: CloseFile?.self) {
      fileClosed = close(file) == 0
    }
    let rootClosed = closeRoot(root) == 0
    guard fileClosed, rootClosed else { return nil }
    return result
  }

  private func withImageFile<T>(
    _ image: UnsafeRawPointer, protocolFor: HandleProtocol,
    path: UnsafeBufferPointer<UInt16>, _ body: (UnsafeRawPointer) -> T?
  ) -> T? {
    guard let device = loadedImageDevice(image, protocolFor: protocolFor),
      let fs = simpleFileSystem(on: device, protocolFor: protocolFor)
    else { return nil }
    return withVolumeFile(fs, path: path, body)
  }

  /// Read a nonempty regular file into caller-supplied exclusive loader storage.
  func readImageFile(
    _ image: UnsafeRawPointer, protocolFor: HandleProtocol,
    path: UnsafeBufferPointer<UInt16>, into output: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard validFileOutput(output) else { return nil }
    return withImageFile(image, protocolFor: protocolFor, path: path) { file in
      readRegular(file, into: output)
    }
  }

  /// Measure the file while it is open, let the caller reserve exactly enough
  /// page-rounded loader storage, then read that same open file into it.
  ///
  /// Opening once matters: a size measured from one file instance and bytes
  /// read from another are not evidence of one immutable object. `reserve` is
  /// normally the firmware page allocator rounded up to 4 KiB; it runs while
  /// the file is open and must return private, exclusive storage at least
  /// `size` bytes long. The returned view keeps the full reservation but also
  /// the exact file byte count.
  func readImageFileMeasured(
    _ image: UnsafeRawPointer, protocolFor: HandleProtocol,
    path: UnsafeBufferPointer<UInt16>,
    reserve: (UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> FirmwareFileRead? {
    return withImageFile(image, protocolFor: protocolFor, path: path) { file in
      guard let size = regularFileSize(file), let storage = reserve(size),
        validFileOutput(storage), UInt64(storage.count) >= size,
        readRegularContents(file, size: size, into: storage) != nil
      else { return nil }
      return FirmwareFileRead(storage: storage, bytes: Int(size))
    }
  }

  private enum FilePresence {
    case absent
    case present
    case unknown
  }

  /// Probe one volume without treating an enumeration failure as absence.
  /// EFI_NOT_FOUND is the only negative answer; a directory, media error,
  /// close failure or malformed file protocol is unknown and therefore fails
  /// the complete recovery scan closed.
  private func recoveryFilePresence(
    on fs: UnsafeRawPointer, path: UnsafeBufferPointer<UInt16>
  ) -> FilePresence {
    guard absoluteFilePath(path), let filename = path.baseAddress,
      let volume = fs.load(fromByteOffset: 8, as: OpenVolume?.self)
    else { return .unknown }
    var root: UnsafeRawPointer?
    guard volume(fs, &root) == 0, let root,
      root.load(as: UInt64.self) >= 0x10000,
      let closeRoot = root.load(fromByteOffset: 16, as: CloseFile?.self),
      let open = root.load(fromByteOffset: 8, as: OpenFile?.self)
    else { return .unknown }
    var file: UnsafeRawPointer?
    let status = open(root, &file, filename, 1, 0)
    if status == 0x8000_0000_0000_000e {
      return closeRoot(root) == 0 ? .absent : .unknown
    }
    guard status == 0, let file else {
      _ = closeRoot(root)
      return .unknown
    }
    var result: FilePresence = regularFileEndPosition(file) != nil ? .present : .unknown
    var fileClosed = false
    if let close = file.load(fromByteOffset: 16, as: CloseFile?.self) {
      fileClosed = close(file) == 0
    }
    let rootClosed = closeRoot(root) == 0
    if !fileClosed || !rootClosed { result = .unknown }
    return result
  }

  /// Measure, reserve and read the recovery object on the one recovery file
  /// system. The scan is exhaustive and unordered: zero or multiple readable
  /// copies are both a refusal, and the loaded image's own volume is never a
  /// recovery volume even when it contains the same path. `scratch` receives
  /// the complete firmware handle list and must be 8-byte-aligned fixed
  /// storage; insufficient scratch is no boot, never a partial scan.
  func readRecoveryFileMeasured(
    _ image: UnsafeRawPointer, protocolFor: HandleProtocol, handles: LocateHandles,
    path: UnsafeBufferPointer<UInt16>, scratch: UnsafeMutableRawBufferPointer,
    reserve: (UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> FirmwareFileRead? {
    guard absoluteFilePath(path), let filename = path.baseAddress,
      let bootDevice = loadedImageDevice(image, protocolFor: protocolFor),
      let list = scratch.baseAddress, scratch.count >= MemoryLayout<UInt>.stride,
      UInt(bitPattern: list) & 7 == 0,
      disjointFirmwareStorage(
        UInt64(UInt(bitPattern: list)), UInt64(scratch.count),
        UnsafeRawPointer(filename), path.count * MemoryLayout<UInt16>.stride)
    else { return nil }
    var guid = simpleFileSystemGUID()
    var length = UInt(scratch.count)
    let found: UnsafeRawPointer? = withUnsafeBytes(of: &guid) { bytes in
      guard handles(2, bytes.baseAddress!, nil, &length, list) == 0,
        length <= UInt(scratch.count), length % UInt(MemoryLayout<UInt>.stride) == 0
      else { return nil }
      var candidate: UnsafeRawPointer?
      var matches = 0
      var unknown = 0
      for index in 0..<Int(length / UInt(MemoryLayout<UInt>.stride)) {
        let bits = list.load(
          fromByteOffset: index * MemoryLayout<UInt>.stride, as: UInt.self)
        guard bits != 0, let handle = UnsafeRawPointer(bitPattern: bits)
        else {
          unknown += 1
          continue
        }
        if handle == bootDevice { continue }
        guard let fs = simpleFileSystem(on: handle, protocolFor: protocolFor)
        else {
          unknown += 1
          continue
        }
        switch recoveryFilePresence(on: fs, path: path) {
        case .absent: break
        case .present:
          matches += 1
          candidate = fs
        case .unknown: unknown += 1
        }
      }
      return matches == 1 && unknown == 0 ? candidate : nil
    }
    guard let fs = found else { return nil }
    return withVolumeFile(fs, path: path) { file in
      guard let size = regularFileSize(file), let storage = reserve(size),
        validFileOutput(storage), UInt64(storage.count) >= size,
        readRegularContents(file, size: size, into: storage) != nil
      else { return nil }
      return FirmwareFileRead(storage: storage, bytes: Int(size))
    }
  }

  private func readMeasuredVolumeFile(
    _ fs: UnsafeRawPointer, path: UnsafeBufferPointer<UInt16>,
    reserve: (UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> FirmwareFileRead? {
    withVolumeFile(fs, path: path) { file in
      guard let size = regularFileSize(file), let storage = reserve(size),
        validFileOutput(storage), UInt64(storage.count) >= size,
        readRegularContents(file, size: size, into: storage) != nil
      else { return nil }
      return FirmwareFileRead(storage: storage, bytes: Int(size))
    }
  }

  private enum RecoveryPairPresence {
    case absent
    case complete
    case incomplete
    case unknown
  }

  private func recoveryPairPresence(
    on fs: UnsafeRawPointer,
    archivePath: UnsafeBufferPointer<UInt16>,
    signaturePath: UnsafeBufferPointer<UInt16>
  ) -> RecoveryPairPresence {
    let archive = recoveryFilePresence(on: fs, path: archivePath)
    let signature = recoveryFilePresence(on: fs, path: signaturePath)
    if archive == .unknown || signature == .unknown { return .unknown }
    if archive == .present && signature == .present { return .complete }
    if archive == .absent && signature == .absent { return .absent }
    return .incomplete
  }

  /// Measure, reserve and read a recovery archive and detached signature from
  /// the same file-system volume. A complete pair on one volume and a partial
  /// pair on another is never a valid recovery installation: independently
  /// unique files could otherwise be combined across volumes even though the
  /// signature authorizes only the archive beside it. Partial copies and
  /// enumeration uncertainty both fail closed.
  func readRecoveryBootSetPairMeasured(
    _ image: UnsafeRawPointer, protocolFor: HandleProtocol, handles: LocateHandles,
    archivePath: UnsafeBufferPointer<UInt16>, signaturePath: UnsafeBufferPointer<UInt16>,
    scratch: UnsafeMutableRawBufferPointer,
    reserveArchive: (UInt64) -> UnsafeMutableRawBufferPointer?,
    reserveSignature: (UInt64) -> UnsafeMutableRawBufferPointer?
  ) -> (archive: FirmwareFileRead, signature: FirmwareFileRead)? {
    guard absoluteFilePath(archivePath), absoluteFilePath(signaturePath),
      let archiveName = archivePath.baseAddress, let signatureName = signaturePath.baseAddress,
      let bootDevice = loadedImageDevice(image, protocolFor: protocolFor),
      let list = scratch.baseAddress, scratch.count >= MemoryLayout<UInt>.stride,
      UInt(bitPattern: list) & 7 == 0,
      disjointFirmwareStorage(
        UInt64(UInt(bitPattern: list)), UInt64(scratch.count),
        UnsafeRawPointer(archiveName), archivePath.count * MemoryLayout<UInt16>.stride),
      disjointFirmwareStorage(
        UInt64(UInt(bitPattern: list)), UInt64(scratch.count),
        UnsafeRawPointer(signatureName), signaturePath.count * MemoryLayout<UInt16>.stride)
    else { return nil }
    var guid = simpleFileSystemGUID()
    var length = UInt(scratch.count)
    let found: UnsafeRawPointer? = withUnsafeBytes(of: &guid) { bytes in
      guard handles(2, bytes.baseAddress!, nil, &length, list) == 0,
        length <= UInt(scratch.count), length % UInt(MemoryLayout<UInt>.stride) == 0
      else { return nil }
      var candidate: UnsafeRawPointer?
      var matches = 0
      var unknown = 0
      for index in 0..<Int(length / UInt(MemoryLayout<UInt>.stride)) {
        let bits = list.load(
          fromByteOffset: index * MemoryLayout<UInt>.stride, as: UInt.self)
        guard bits != 0, let handle = UnsafeRawPointer(bitPattern: bits)
        else {
          unknown += 1
          continue
        }
        if handle == bootDevice { continue }
        guard let fs = simpleFileSystem(on: handle, protocolFor: protocolFor)
        else {
          unknown += 1
          continue
        }
        switch recoveryPairPresence(
          on: fs, archivePath: archivePath, signaturePath: signaturePath
        ) {
        case .absent: break
        case .complete:
          matches += 1
          candidate = fs
        case .incomplete, .unknown: unknown += 1
        }
      }
      return matches == 1 && unknown == 0 ? candidate : nil
    }
    guard let fs = found,
      let archive = readMeasuredVolumeFile(fs, path: archivePath, reserve: reserveArchive),
      let signature = readMeasuredVolumeFile(fs, path: signaturePath, reserve: reserveSignature)
    else { return nil }
    return (archive: archive, signature: signature)
  }

  /// Determine a regular file's exact size and leave it positioned at zero.
  /// SetPosition(END) is defined for regular files, not directories.
  private func regularFileEndPosition(_ file: UnsafeRawPointer) -> UInt64? {
    guard file.load(as: UInt64.self) >= 0x10000,
      let tell = file.load(fromByteOffset: 48, as: Tell?.self),
      let seek = file.load(fromByteOffset: 56, as: Position?.self)
    else { return nil }
    var size: UInt64 = 0
    guard seek(file, .max) == 0, tell(file, &size) == 0, seek(file, 0) == 0
    else { return nil }
    return size
  }

  func regularFileSize(_ file: UnsafeRawPointer) -> UInt64? {
    guard let size = regularFileEndPosition(file), size > 0, size <= UInt64(Int.max)
    else { return nil }
    return size
  }

  /// Read exactly `size` bytes from the start of the same open file, then prove
  /// end-of-file with one zero-length read. Writes begin only after the size
  /// has been validated against the output by the caller.
  func readRegularContents(
    _ file: UnsafeRawPointer, size: UInt64, into output: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard validFileOutput(output), let base = output.baseAddress, size > 0,
      size <= UInt64(output.count), file.load(as: UInt64.self) >= 0x10000,
      let read = file.load(fromByteOffset: 32, as: Read?.self)
    else { return nil }
    var offset: UInt = 0
    while offset < UInt(size) {
      let remaining = UInt(size) - offset
      var got = remaining
      guard read(file, &got, base.advanced(by: Int(offset))) == 0, got > 0, got <= remaining else {
        return nil
      }
      offset += got
    }
    var extra: UInt8 = 0
    var n: UInt = 1
    guard read(file, &n, &extra) == 0, n == 0 else { return nil }
    return Int(size)
  }

  func readRegular(_ file: UnsafeRawPointer, into output: UnsafeMutableRawBufferPointer) -> Int? {
    guard validFileOutput(output), let size = regularFileSize(file), size <= UInt64(output.count)
    else { return nil }
    return readRegularContents(file, size: size, into: output)
  }
#endif
