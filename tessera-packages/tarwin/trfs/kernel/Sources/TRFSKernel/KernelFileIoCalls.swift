import TRFS
import TarwinFsWire
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

@_semantics("tarwin.context.any")
private func outcome(_ code: UInt32) -> FileIoOutcome {
  switch code {
  case FileCode.invalidHandle: return .invalidHandle
  case FileCode.wrongType: return .wrongType
  case FileCode.accessDenied: return .accessDenied
  default: return .invalidArgument
  }
}

extension KernelFileContext: FileIoContext {
  public var userRange: Range<UInt64> { calls.userRange }

  public mutating func preflight(file: UInt64, need: UInt64, port: UInt64) -> FileIoOutcome? {
    if case .failure(let code) = operand(file, kind: TarwinKind.file, need: need) {
      return outcome(code)
    }
    if case .failure(let code) = self.port(port) { return outcome(code) }
    return nil
  }


  /// A file call changed a file's contents: tell its watches, and end the
  /// version new mappings of it would share.
  // Invariant: `files` and `memory` are the pinned storage the initializer
  // was promised.
  func modified(_ view: FileObjectView) {
    let none = unsafe UnsafeBufferPointer<UInt8>(start: nil, count: 0)
    unsafe files.pointee.post(
      volume: view.volume, mount: view.mount, object: view.object, event: TrfsWatchMask.modified,
      node: view.object, cookie: 0, name: none, recursiveOnly: false,
      notify: { unsafe notify($0) })
    unsafe memory.pointee.changed(volume: view.volume, mount: view.mount, object: view.object)
  }

  /// Move bytes from a file to one sink through the mount's bounce buffer, a
  /// piece at a time. `move` copies a piece to the sink at the given position
  /// of the transfer. Answers the bytes transferred; an error only when none
  /// were. Writes do not use this staging path: their input is copied into
  /// one volume transaction instead.
  // Invariant: The bounce buffer and merge page are this operation's while
  // it holds the mount.
  private func transfer(
    _ mount: inout KernelMount<M.Media>, _ file: TrfsFileCapability, offset: UInt64,
    length: UInt64, done: inout UInt64,
    move: (UInt64, UnsafeMutableRawBufferPointer) -> Bool
  ) -> UInt32? {
    var at: UInt64 = 0
    while at < length {
      let size = unsafe Int(min(length - at, UInt64(mount.bounce.count)))
      let piece = unsafe UnsafeMutableRawBufferPointer(rebasing: mount.bounce[0..<size])
      // A read has no append sentinel. UInt64.max is already EOF, and no
      // honest volume can produce a byte there that would make the next
      // position wrap; even then arithmetic must fail closed rather than
      // restart the range at zero.
      let position: UInt64
      if offset == .max {
        position = .max
      } else {
        guard done <= UInt64.max - offset else { return FileCode.outOfRange }
        position = offset + done
      }
      switch unsafe mount.namespace.readFile(
        in: mount.volume, file: file, offset: position, into: piece, mergePage: mount.merge)
      {
      case .failure(let error): return FileCode.of(error)
      case .success(let count):
        let read = unsafe UnsafeMutableRawBufferPointer(rebasing: piece[0..<count])
        guard unsafe count == 0 || move(at, read) else { return FileCode.invalidArgument }
        done += UInt64(count)
        // The end of the file.
        guard count == size else { return nil }
      }
      at += UInt64(size)
    }
    return nil
  }

  /// One copied scatter/gather entry. The wire entries are little-endian
  /// (pointer, byte count) pairs; `list` is the mount's kernel copy, so the
  /// user cannot change it between validation and the write transaction.
  // Invariant: `index` names a whole 16-byte entry inside `list`.
  static func scatterEntry(_ list: UnsafeRawBufferPointer, at index: Int) -> (UInt64, UInt64) {
    let at = index * 16
    return unsafe (
      UInt64(littleEndian: list.loadUnaligned(fromByteOffset: at, as: UInt64.self)),
      UInt64(littleEndian: list.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self))
    )
  }

  public mutating func io(
    file: UInt64, offset: UInt64, buffers: UInt64, bufferCount: UInt32, write: Bool, port: UInt64,
    key: UInt64
  ) -> FileIoOutcome {
    let found: FileOperand
    switch operand(file, kind: TarwinKind.file, need: write ? TarwinRights.write : TarwinRights.read)
    {
    case .failure(let code): return outcome(code)
    case .success(let operand): found = operand
    }
    guard
      let reservation = reserve(
        port: port, object: found.view.koid, name: file, key: key, kind: Self.completionIo)
    else { return portRefusal(port).map(outcome) ?? .quotaExceeded }
    let view = found.view
    // What mappings changed is in the file before it is read or overwritten;
    // when it cannot be written back, the call does not run on stale bytes.
    guard settle(view) else {
      complete(reservation, .failed(FileCode.ioFailed))
      return .submitted
    }
    var context = self
    let range = calls.userRange
    let ran = calls.machine.withMount(volume: view.volume, mount: view.mount) {
      mount -> FileAnswer in
      var done: UInt64 = 0
      var failure: UInt32? = nil
      if write {
        // Copy the bounded scatter list once. Validation, append-position
        // selection, the file-size ceiling and the transaction itself all
        // use these entries; user memory cannot change them in between.
        let entries = Int(bufferCount)
        let listBytes = entries * 16
        guard unsafe listBytes <= mount.scatter.count else { return .failed(FileCode.invalidArgument) }
        let copiedList = unsafe UnsafeMutableRawBufferPointer(rebasing: mount.scatter[..<listBytes])
        guard unsafe context.calls.readBytes(from: buffers, into: copiedList) else {
          return .failed(FileCode.invalidArgument)
        }
        let list = UnsafeRawBufferPointer(copiedList)
        var total: UInt64 = 0
        for entry in 0..<entries {
          let pair = unsafe Self.scatterEntry(list, at: entry)
          guard userBufferInRange(pair.0, pair.1, range.lowerBound, range.upperBound) else {
            return .failed(FileCode.invalidArgument)
          }
          guard pair.1 <= UInt64.max - total else { return .failed(FileCode.outOfRange) }
          total += pair.1
        }
        guard total <= UInt64(Int.max) else { return .failed(FileCode.outOfRange) }
        var entry = 0
        var consumed: UInt64 = 0
        var inputFailed = false
        let written = unsafe mount.namespace.writeFile(
          in: &mount.volume, file: found.file, offset: offset, count: Int(total),
          mergePage: mount.merge, limit: mount.fileSizeLimit
        ) { _, piece in
          var filled = 0
          while filled < piece.count {
            while entry < entries {
              let length = unsafe Self.scatterEntry(list, at: entry).1
              if consumed < length { break }
              entry += 1
              consumed = 0
            }
            guard entry < entries else {
              inputFailed = true
              return false
            }
            let pair = unsafe Self.scatterEntry(list, at: entry)
            let take = min(UInt64(piece.count - filled), pair.1 - consumed)
            let count = Int(take)
            let target = unsafe UnsafeMutableRawBufferPointer(
              rebasing: piece[filled..<(filled + count)])
            guard unsafe context.calls.readBytes(from: pair.0 + consumed, into: target) else {
              inputFailed = true
              return false
            }
            filled += count
            consumed += take
          }
          return true
        }
        switch written {
        case .success(let count): done = UInt64(count)
        case .failure(let error):
          failure = inputFailed ? FileCode.invalidArgument : FileCode.of(error)
        }
      } else {
        var index: UInt64 = 0
        while index < UInt64(bufferCount), failure == nil {
          // One (pointer, length) pair of the caller's list at a time: the
          // list is read once, entry by entry, as it is used.
          var pair: (UInt64, UInt64) = (0, 0)
          let copied = withUnsafeMutableBytes(of: &pair) {
            unsafe context.calls.readBytes(from: buffers + index * 16, into: $0)
          }
          guard copied, userBufferInRange(pair.0, pair.1, range.lowerBound, range.upperBound) else {
            failure = FileCode.invalidArgument
            break
          }
          let before = done
          failure = unsafe context.transfer(
            &mount, found.file, offset: offset, length: pair.1, done: &done
          ) { at, piece in
            unsafe context.calls.writeBytes(to: pair.0 + at, from: UnsafeRawBufferPointer(piece))
          }
          // A buffer that was not filled ends the transfer.
          if done - before != pair.1 { break }
          index += 1
        }
      }
      if write, done != 0 { context.modified(view) }
      // A read is short only at end-of-file. An error after an earlier
      // piece is not EOF evidence and must not be reshaped into a short
      // read merely because that piece reached memory.
      if !write, let failure { return .failed(failure) }
      if write, done == 0, let failure { return .failed(failure) }
      return FileAnswer(result0: done)
    }
    let answer =
      ran
      ?? serverIo(found, offset: offset, buffers: buffers, bufferCount: bufferCount, write: write)
    complete(reservation, answer ?? .failed(FileCode.invalidHandle))
    return .submitted
  }

  // Invariant: A grant leaves the epoch holding its own reference to the
  // memory object, which keeps the header alive until the grant is dropped.
  public mutating func ioMemory(
    file: UInt64, offset: UInt64, memory: UInt64, memoryOffset: UInt64, length: UInt64,
    write: Bool, port: UInt64, key: UInt64
  ) -> FileIoOutcome {
    let found: FileOperand
    switch operand(file, kind: TarwinKind.file, need: write ? TarwinRights.write : TarwinRights.read)
    {
    case .failure(let code): return outcome(code)
    case .success(let operand): found = operand
    }
    guard memoryOffset <= UInt64.max - length else { return .outOfRange }
    var refused: UInt32 = 0
    var header: UnsafePointer<ObjectHeader>? = nil
    var pinned: ObjectGrant? = nil
    calls.withRead { reader, _ in
      switch reader.pinWithinEpoch(
        memory, kind: TarwinKind.memory, need: write ? TarwinRights.read : TarwinRights.write)
      {
      case .invalidHandle: refused = FileCode.invalidHandle
      case .wrongType: refused = FileCode.wrongType
      case .accessDenied: refused = FileCode.accessDenied
      case .found(let grant):
        unsafe header = grant.header
        pinned = consume grant
      }
    }
    guard let header = unsafe header else { return outcome(refused) }
    let view = found.view
    let machine = calls.machine
    var result = FileIoOutcome.quotaExceeded
    if let reservation = reserve(
      port: port, object: view.koid, name: file, key: key, kind: Self.completionIo)
    {
      let context = self
      var ran: FileAnswer? = .failed(FileCode.ioFailed)
      if settle(view) {
        ran = machine.withMount(volume: view.volume, mount: view.mount) { mount -> FileAnswer in
          var done: UInt64 = 0
          var failure: UInt32? = nil
          if write {
            guard length <= UInt64(Int.max) else { return .failed(FileCode.outOfRange) }
            var inputFailed = false
            let written = unsafe mount.namespace.writeFile(
              in: &mount.volume, file: found.file, offset: offset, count: Int(length),
              mergePage: mount.merge, limit: mount.fileSizeLimit
            ) { at, piece in
              guard
                unsafe machine.copyMemory(
                  header, offset: memoryOffset + UInt64(at), bytes: piece, store: false)
              else {
                inputFailed = true
                return false
              }
              return true
            }
            switch written {
            case .success(let count): done = UInt64(count)
            case .failure(let error):
              failure = inputFailed ? FileCode.outOfRange : FileCode.of(error)
            }
          } else {
            failure = unsafe context.transfer(
              &mount, found.file, offset: offset, length: length, done: &done
            ) { at, piece in
              unsafe machine.copyMemory(header, offset: memoryOffset + at, bytes: piece, store: true)
            }
          }
          if write, done != 0 { context.modified(view) }
          // Memory-object reads carry the same rule: damage or an invalid
          // destination is an error for the call, never a fabricated EOF.
          if !write, let failure {
            return .failed(failure == FileCode.invalidArgument ? FileCode.outOfRange : failure)
          }
          if write, done == 0, let failure {
            return .failed(failure == FileCode.invalidArgument ? FileCode.outOfRange : failure)
          }
          return FileAnswer(result0: done)
        }
      }
      let answer =
        unsafe ran
        ?? context.serverIoMemory(
          found, offset: offset, header: header, memoryOffset: memoryOffset, length: length,
          write: write)
      complete(reservation, answer ?? .failed(FileCode.invalidHandle))
      result = .submitted
    } else if let code = portRefusal(port) {
      result = outcome(code)
    }
    calls.withRead { _, lifecycle in
      if let grant = pinned.take() { _ = unsafe grant.drop { unsafe lifecycle.retire($0) } }
    }
    return result
  }

  // Invariant: `files` is the pinned storage the initializer was promised.
  // The operation number and exact argument count are validated below rather
  // than trusted from the provider.
  public mutating func control(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> FileIoOutcome
  {
    // `number` and the argument count are part of the operation's authority,
    // not conveniences of the provider: an unknown or truncated direct
    // control cannot fall through into another shape or index a word it does
    // not have.
    let argumentCount: Int
    switch number {
    case TarwinCall.fileSync, TarwinCall.fileResize, TarwinCall.fileClone:
      argumentCount = 4
    case TarwinCall.fileAllocate, TarwinCall.fileLock:
      argumentCount = 6
    case TarwinCall.fileUnlock:
      argumentCount = 3
    default:
      return .invalidArgument
    }
    guard words.count == argumentCount else { return .invalidArgument }
    let files = unsafe self.files
    let need: UInt64
    switch number {
    case TarwinCall.fileResize, TarwinCall.fileAllocate, TarwinCall.fileClone:
      need = TarwinRights.write
    default: need = 0
    }
    let found: FileOperand
    switch unsafe operand(words[0], kind: TarwinKind.file, need: need) {
    case .failure(let code): return outcome(code)
    case .success(let operand): found = operand
    }
    let view = found.view
    let context = self
    if number == TarwinCall.fileUnlock {
      let unlocked = unsafe files.pointee.unlock(view, offset: words[1], length: words[2]) {
        context.complete($0, .failed($1))
      }
      switch unlocked {
      case .ok: return .submitted
      case .invalid: return .invalidArgument
      case .full: return .quotaExceeded
      }
    }
    let portWord = number == TarwinCall.fileAllocate || number == TarwinCall.fileLock ? 4 : 2
    var reservation = unsafe reserve(
      port: words[portWord], object: view.koid, name: words[0], key: words[portWord + 1],
      kind: Self.completionIo)
    guard reservation != nil else {
      return unsafe portRefusal(words[portWord]).map(outcome) ?? .quotaExceeded
    }
    // The provider rejects enum and flags words outside their wire spaces
    // synchronously. The object boundary keeps that space closed too, so a
    // malformed direct control call can never become a shared lock by
    // default, an unspelled synchronization, an allocation mode the format
    // does not have, or a clone of a file onto itself. The refusal is still
    // the call's asynchronous completion: it is reported here only after the
    // reservation exists, and nothing about the file or its locks changes.
    let malformedControl: Bool
    switch number {
    case TarwinCall.fileSync:
      let options = unsafe words[1]
      malformedControl = options > 1
    case TarwinCall.fileAllocate:
      let options = unsafe words[3]
      malformedControl = options & ~3 != 0 || options & 3 == 3
    case TarwinCall.fileClone:
      let destination = unsafe words[0]
      let source = unsafe words[1]
      malformedControl = destination == source
    case TarwinCall.fileLock:
      let mode = unsafe words[3]
      malformedControl = mode > 1
    default:
      malformedControl = false
    }
    if malformedControl {
      if let reservation = reservation.take() {
        complete(reservation, .failed(FileCode.invalidArgument))
      }
      return .submitted
    }
    if number == TarwinCall.fileLock {
      let started = unsafe files.pointee.lock(
        view, offset: words[1], length: words[2], mode: words[3] == 1 ? .exclusive : .shared,
        reservation: &reservation)
      // A waiting lock keeps the reservation; every other answer is now.
      guard let reservation = reservation.take() else { return .submitted }
      switch started {
      case .acquired, .waiting: complete(reservation, FileAnswer())
      case .full: complete(reservation, .failed(FileCode.limit))
      case .invalid: complete(reservation, .failed(FileCode.invalidArgument))
      }
      return .submitted
    }
    var source: FileOperand? = nil
    if number == TarwinCall.fileClone {
      switch unsafe operand(words[1], kind: TarwinKind.file, need: TarwinRights.read) {
      case .success(let operand): source = operand
      case .failure(let code):
        if let reservation = reservation.take() { complete(reservation, .failed(code)) }
        return .submitted
      }
      // Handle names are not object identity. A duplicated File is still the
      // same volume object, and cloning that object onto itself is the
      // malformed operation the wire forbids even though the native volume
      // primitive uses a same-object no-op internally.
      if let source, source.view.volume == view.volume, source.view.mount == view.mount,
        source.view.object == view.object
      {
        if let reservation = reservation.take() {
          complete(reservation, .failed(FileCode.invalidArgument))
        }
        return .submitted
      }
    }
    let machine = calls.machine
    // What mappings changed is in the file before it is synchronized, cut,
    // overwritten or copied; a clone copies its source as mappings have it.
    var settled = settle(view)
    if let source, !settle(source.view) { settled = false }
    guard settled else {
      if let reservation = reservation.take() { complete(reservation, .failed(FileCode.ioFailed)) }
      return .submitted
    }
    let ran = machine.withMount(volume: view.volume, mount: view.mount) { mount -> FileAnswer in
      let error: TrfsNamespaceError?
      switch number {
      case TarwinCall.fileSync:
        // TRFS publishes data and metadata together: both options are one
        // flush.
        error = mount.namespace.syncFile(in: mount.volume, file: found.file)
        return error.map { .failed($0) } ?? FileAnswer()
      case TarwinCall.fileResize:
        error = unsafe mount.namespace.resizeFile(
          in: &mount.volume, file: found.file, size: words[1], limit: mount.fileSizeLimit,
          isUnmapped: {
            unsafe context.memory.pointee.isUnmapped(
              volume: view.volume, mount: view.mount, object: view.object, above: $0.lowerBound)
          })
      case TarwinCall.fileAllocate:
        error = unsafe mount.namespace.allocateFile(
          in: &mount.volume, file: found.file, offset: words[1], length: words[2],
          options: UInt32(truncatingIfNeeded: words[3]), limit: mount.fileSizeLimit,
          mergePage: mount.merge)
      case TarwinCall.fileClone:
        guard let source else { return .failed(FileCode.invalidHandle) }
        error = mount.namespace.cloneFile(
          in: &mount.volume, destination: found.file, source: source.file,
          limit: mount.fileSizeLimit)
      default:
        return .failed(FileCode.invalidArgument)
      }
      if let error { return .failed(error) }
      context.modified(view)
      return FileAnswer()
    }
    if let reservation = reservation.take() {
      let answer = unsafe ran ?? context.serverControl(number, words, found, source: source)
      complete(reservation, answer ?? .failed(FileCode.invalidHandle))
    }
    return .submitted
  }

  /// `FileInfo` (LibTessera section 13.2), 48 bytes.
  public mutating func info(file: UInt64, into address: UInt64) -> FileIoOutcome {
    let found: FileOperand
    switch operand(file, kind: TarwinKind.file, need: 0) {
    case .failure(let code): return outcome(code)
    case .success(let operand): found = operand
    }
    let view = found.view
    let native: (Result<TrfsFileInfo, TrfsNamespaceError>, UInt64?)? =
      calls.machine.withMount(volume: view.volume, mount: view.mount) { mount in
        let answer = mount.namespace.fileInfo(in: mount.volume, file: found.file)
        guard let snapshot = mount.volume.snapshot else { return (answer, nil) }
        return (answer, mount.volume.allocatedBytes(of: found.file.object, in: snapshot))
      }
    let read = native?.0 ?? serverFileInfo(found)
    guard case .success(let info)? = read else {
      return read == nil ? .invalidHandle : .internalError
    }
    let blockMask = UInt64(info.blockSize) &- 1
    var allocated = (info.size &+ blockMask) & ~blockMask
    if info.size > UInt64.max - blockMask { allocated = .max }
    if let native {
      guard let backed = native.1 else { return .internalError }
      allocated = backed
    }
    var record: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) = (
      info.size, allocated, 0,
      UInt64(info.blockSize) | UInt64(UInt32(truncatingIfNeeded: info.mode)) << 32, info.node,
      info.volume
    )
    let written = withUnsafeBytes(of: &record) {
      unsafe calls.writeBytes(to: address, from: $0)
    }
    return written ? .submitted : .invalidArgument
  }
}
