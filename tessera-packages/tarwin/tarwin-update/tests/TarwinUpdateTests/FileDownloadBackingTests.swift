import LibTesseraNative
import LibTesseraTarwin
import TarwinABI
import TarwinSyscall
import TarwinUpdate
import TarwinUpdateFiles
import Testing

// §29.1 over LibTessera.md section 14: the file-backed byte storage of a
// train download, against a scripted kernel file object. Operations complete
// through the caller's port exactly as the asynchronous File calls do.
private final class FileKernelGate: NativeGate {
  let isa: CallISA = .x64
  var bytes: [UInt8]
  var shortTransfers = false
  var ioError = false

  private var nextHandle: UInt64 = 100
  private var ports: Set<UInt64> = []
  private var completions: [Completion] = []

  private(set) var reads: [(offset: Int, count: Int)] = []
  private(set) var writes: [(offset: Int, count: Int)] = []
  private(set) var syncs: [UInt64] = []
  private(set) var closedHandles: [UInt64] = []
  private(set) var opens: [(node: UInt64, mode: UInt64)] = []
  private(set) var resizes: [UInt64] = []
  private(set) var locks: [(offset: UInt64, length: UInt64, mode: UInt64)] = []
  private(set) var unlocks: [(offset: UInt64, length: UInt64)] = []
  var resizeError = false

  init(bytes: Int) { self.bytes = [UInt8](repeating: 0, count: bytes) }

  private func error(_ code: ErrorCode) -> CallResult {
    CallResult(status: TesseraError(code, subsystem: .kernel).status)
  }

  private func complete(
    key: UInt64, result0: UInt64 = 0, error: ErrorCode? = nil,
    kind: CompletionKind = .io
  ) {
    var completion = Completion(key: key)
    completion.result0 = result0
    completion.words.3 = UInt64(kind.rawValue).littleEndian
    if let error {
      let failure = TesseraError(error, subsystem: .kernel)
      completion.words.1 = failure.status.littleEndian
      completion.words.2 = failure.detail.littleEndian
    }
    completions.append(completion)
  }

  private func buffer(_ word: UInt64) -> Buffer? {
    guard let pointer = UnsafePointer<Buffer>(bitPattern: UInt(word)) else { return nil }
    return pointer.pointee
  }

  func enter(number: UInt64, registers r: CallRegisters) -> CallResult {
    switch number {
    case TarwinSyscall.TarwinCall.portCreate:
      nextHandle += 1
      ports.insert(nextHandle)
      return CallResult(first: nextHandle)

    case TarwinSyscall.TarwinCall.fileOpen:
      guard r.a0 == 55, ports.contains(r.a2) else { return error(.invalidArgument) }
      opens.append((r.a0, r.a1))
      complete(key: r.a3, result0: 77, kind: .namespace)
      return CallResult()

    case TarwinSyscall.TarwinCall.fileResize:
      guard r.a0 == 77, ports.contains(r.a2) else { return error(.invalidArgument) }
      if resizeError {
        complete(key: r.a3, error: .noSpace)
      } else {
        let size = Int(r.a1)
        if bytes.count < size { bytes += [UInt8](repeating: 0, count: size - bytes.count) }
        resizes.append(r.a1)
        complete(key: r.a3)
      }
      return CallResult()

    case TarwinSyscall.TarwinCall.fileLock:
      guard r.a0 == 77, ports.contains(r.a4), r.a2 != 0 else {
        return error(.invalidArgument)
      }
      locks.append((r.a1, r.a2, r.a3))
      complete(key: r.a5)
      return CallResult()

    case TarwinSyscall.TarwinCall.fileUnlock:
      guard r.a0 == 77 else { return error(.invalidArgument) }
      unlocks.append((r.a1, r.a2))
      return CallResult()

    case TarwinSyscall.TarwinCall.fileInfo:
      guard r.a0 == 77, r.a1 != 0, let output = UnsafeMutableRawPointer(bitPattern: UInt(r.a1))
      else { return error(.invalidArgument) }
      var info = [UInt8](repeating: 0, count: 48)
      func put(_ value: UInt64, at offset: Int, count: Int) {
        for index in 0..<count { info[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
      }
      put(UInt64(bytes.count), at: 0, count: 8)
      put(UInt64(bytes.count), at: 8, count: 8)
      put(4096, at: 24, count: 4)
      put(3, at: 28, count: 4)
      info.withUnsafeBytes { wire in
        output.copyMemory(from: wire.baseAddress!, byteCount: wire.count)
      }
      return CallResult()

    case TarwinSyscall.TarwinCall.fileRead:
      guard r.a0 == 77, ports.contains(r.a4), r.a3 == 1, let first = buffer(r.a2),
        first.address != 0
      else { return error(.invalidArgument) }
      let offset = Int(r.a1)
      let wanted = Int(first.length)
      guard offset >= 0, wanted >= 0, offset <= bytes.count else {
        complete(key: r.a5, error: .outOfRange)
        return CallResult()
      }
      var count = min(wanted, bytes.count - offset)
      if shortTransfers, count > 1 { count -= 1 }
      if count > 0, let output = UnsafeMutableRawPointer(bitPattern: UInt(first.address)) {
        bytes.withUnsafeBytes { input in
          output.copyMemory(from: input.baseAddress!.advanced(by: offset), byteCount: count)
        }
      }
      reads.append((offset, wanted))
      complete(key: r.a5, result0: UInt64(count), error: ioError ? .noSpace : nil)
      return CallResult()

    case TarwinSyscall.TarwinCall.fileWrite:
      guard r.a0 == 77, ports.contains(r.a4), r.a3 == 1, let first = buffer(r.a2),
        first.address != 0
      else { return error(.invalidArgument) }
      let offset = Int(r.a1)
      let wanted = Int(first.length)
      guard offset >= 0, wanted >= 0, offset + wanted <= bytes.count else {
        complete(key: r.a5, error: .outOfRange)
        return CallResult()
      }
      var count = wanted
      if shortTransfers, count > 1 { count -= 1 }
      if count > 0, let input = UnsafeRawPointer(bitPattern: UInt(first.address)) {
        for i in 0..<count { bytes[offset + i] = input.load(fromByteOffset: i, as: UInt8.self) }
      }
      writes.append((offset, wanted))
      complete(key: r.a5, result0: UInt64(count), error: ioError ? .noSpace : nil)
      return CallResult()

    case TarwinSyscall.TarwinCall.fileSync:
      guard r.a0 == 77, ports.contains(r.a2) else { return error(.invalidArgument) }
      syncs.append(r.a1)
      complete(key: r.a3, error: ioError ? .noSpace : nil)
      return CallResult()

    case TarwinSyscall.TarwinCall.portWait:
      guard ports.contains(r.a0), r.a1 != 0, r.a2 >= 1, !completions.isEmpty else {
        return error(.timeout)
      }
      var completion = completions.removeFirst()
      withUnsafeBytes(of: &completion) { bytes in
        UnsafeMutableRawPointer(bitPattern: UInt(r.a1))!.copyMemory(
          from: bytes.baseAddress!, byteCount: bytes.count)
      }
      return CallResult(first: 1)

    case TarwinSyscall.TarwinCall.handleClose:
      ports.remove(r.a0)
      closedHandles.append(r.a0)
      return CallResult()

    default:
      return error(.unsupported)
    }
  }
}

@Suite struct FileDownloadBackingTests {
  @Test func exactPositionalIOAndDurableFlushServeTheDownloadJournal() throws {
    let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: 5000, alignment: 4096)
    defer { staging.deallocate() }
    for i in 0..<staging.count { staging[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
    let gate = FileKernelGate(bytes: trainDownloadBackingBytes(stagedBytes: staging.count))
    let backing = try #require(FileTrainDownloadBacking(tessera: LibTessera(gate: gate), file: Handle(raw: 77)))
    var store = JournaledTrainDownloadStore(staging: staging, backing: backing)

    let stagedStored = store.storeStaged(100..<900)
    #expect(stagedStored)
    let checkpoint = [UInt8](repeating: 5, count: trainDownloadCheckpointBytes)
    let recordStored = checkpoint.withUnsafeBytes { store.storeRecord($0) }
    #expect(recordStored)
    #expect(gate.writes.count >= 2)
    #expect(gate.writes[0].offset == trainDownloadStagingOffset + 100)
    #expect(gate.writes[0].count == 800)
    #expect(gate.syncs == [UInt64(SyncOptions.all.rawValue), UInt64(SyncOptions.all.rawValue)])

    var loaded = [UInt8](repeating: 0, count: 800)
    let read = loaded.withUnsafeMutableBytes {
      backing.read(at: trainDownloadStagingOffset + 100, into: $0)
    }
    #expect(read)
    #expect(loaded == Array(staging[100..<900]))
    backing.close()
    #expect(gate.closedHandles.count == 2)
    #expect(!backing.file.isValid)
  }

  @Test func shortOrRefusedTransfersAndSyncErrorsAreNotExactIO() throws {
    let gate = FileKernelGate(bytes: 16_384)
    let backing = try #require(FileTrainDownloadBacking(tessera: LibTessera(gate: gate), file: Handle(raw: 77)))
    let input = [UInt8](repeating: 0, count: 64)
    var output = [UInt8](repeating: 9, count: 64)

    input.withUnsafeBytes { bytes in
      #expect(backing.write(at: 128, from: bytes))
    }
    output.withUnsafeMutableBytes { bytes in
      #expect(backing.read(at: 128, into: bytes))
    }
    #expect(output == input)

    gate.shortTransfers = true
    let shortWrite = input.withUnsafeBytes { backing.write(at: 256, from: $0) }
    let shortRead = output.withUnsafeMutableBytes { backing.read(at: 128, into: $0) }
    #expect(!shortWrite)
    #expect(!shortRead)
    #expect(backing.lastError?.code == .internal)

    gate.shortTransfers = false
    gate.ioError = true
    #expect(!backing.flush())
    #expect(backing.lastError?.code == .noSpace)
  }

  @Test func zeroLengthIOIsExactAndOutOfRangeOffsetsWriteNothing() throws {
    let gate = FileKernelGate(bytes: 16_384)
    let backing = try #require(FileTrainDownloadBacking(tessera: LibTessera(gate: gate), file: Handle(raw: 77)))
    let empty = UnsafeMutableRawBufferPointer(start: nil, count: 0)
    #expect(backing.read(at: 0, into: empty))
    #expect(backing.write(at: 0, from: UnsafeRawBufferPointer(empty)))
    #expect(gate.reads.isEmpty && gate.writes.isEmpty)

    var byte = [UInt8(1)]
    #expect(!byte.withUnsafeMutableBytes { backing.read(at: -1, into: $0) })
    #expect(!byte.withUnsafeBytes { backing.write(at: -1, from: $0) })
    #expect(gate.reads.isEmpty && gate.writes.isEmpty)
    backing.close()
    #expect(!backing.flush())
  }
  @Test func preparingANodeLocksItBeforeGrowingItAndNeverTruncatesIt() throws {
    let stagingBytes = 5000
    let required = UInt64(trainDownloadBackingBytes(stagedBytes: stagingBytes))
    let gate = FileKernelGate(bytes: 1024)
    let backing = try #require(
      FileTrainDownloadBacking(
        tessera: LibTessera(gate: gate), node: Handle(raw: 55), stagingBytes: stagingBytes))

    #expect(gate.opens.count == 1)
    #expect(gate.opens[0].node == 55)
    #expect(gate.opens[0].mode == UInt64(OpenMode.read.union(.write).rawValue))
    #expect(gate.locks.count == 1)
    #expect(gate.locks[0].offset == 0)
    #expect(gate.locks[0].length == required)
    #expect(gate.locks[0].mode == UInt64(LockMode.exclusive.rawValue))
    #expect(gate.resizes == [required])
    #expect(gate.syncs == [UInt64(SyncOptions.all.rawValue)])
    #expect(backing.lockedBytes == required)
    backing.close()
    #expect(gate.unlocks.count == 1)
    #expect(gate.unlocks[0].offset == 0)
    #expect(gate.unlocks[0].length == required)

    gate.bytes += [UInt8](repeating: 0, count: 128)
    gate.resizes.removeAll()
    gate.syncs.removeAll()
    gate.locks.removeAll()
    gate.unlocks.removeAll()
    let larger = try #require(
      FileTrainDownloadBacking(
        tessera: LibTessera(gate: gate), node: Handle(raw: 55), stagingBytes: stagingBytes))
    #expect(larger.lockedBytes == required)
    #expect(gate.resizes.isEmpty)
    #expect(gate.syncs.isEmpty)
    larger.close()
  }

  @Test func aFailedPreparationReleasesTheLockAndEveryHandle() throws {
    let gate = FileKernelGate(bytes: 1)
    gate.resizeError = true
    let backing = FileTrainDownloadBacking(
      tessera: LibTessera(gate: gate), node: Handle(raw: 55), stagingBytes: 5000)
    #expect(backing == nil)
    let required = UInt64(trainDownloadBackingBytes(stagedBytes: 5000))
    #expect(gate.locks.count == 1)
    #expect(gate.locks[0].length == required)
    #expect(gate.unlocks.count == 1)
    #expect(gate.unlocks[0].length == required)
    #expect(gate.closedHandles.count == 2)

    let openBacking = try #require(FileTrainDownloadBacking(
      tessera: LibTessera(gate: gate), file: Handle(raw: 77)))
    #expect(openBacking.lockedBytes == 0)
    openBacking.close()
    #expect(gate.unlocks.count == 1, "an unprepared backing invented no unlock")
  }

}
