import Foundation
import TarwinSecurity
import TarwinSecurityKernel

/// Protected memory as an architecture provides it, modelled for tests: the
/// words can be read by anyone and stored only by a thread that runs for a
/// CPU, has interrupts masked and has its alias open for the word's page.
/// A thread runs for a CPU inside `run(cpu:)`.
final class ModelPort: ProtectedMemoryPort, @unchecked Sendable {
  struct CPU {
    var maskDepth = 0
    var aliasPage: Int?
  }

  let cpuCount: Int
  let pageWordCount: Int
  let wordCount: Int
  let requiresProtectionKeyAdmission: Bool
  private let words: UnsafeMutablePointer<UInt64>
  private let cpus: UnsafeMutablePointer<CPU>
  private static let key: pthread_key_t = {
    var key = pthread_key_t()
    pthread_key_create(&key, nil)
    return key
  }()

  /// Set by a test: closing an alias fails from now on.
  var closeFails = false
  /// Set by a test: called while an alias is open, in place of nothing.
  var whileAliasOpens: (() -> Void)?
  /// Set by a test: called before each protected-word read, in place of
  /// nothing. Lookups use this to compose exact read/write interleavings.
  var whileLoading: ((Int) -> Void)?
  /// Set by a test: called before each gated protected-word store, in place
  /// of nothing. Publication-order tests use it to record the exact edges.
  var whileStoring: ((Int, UInt64) -> Void)?
  private(set) var refusedStores = 0
  private let counterLock = NSLock()

  var protectedRunBytes: UnsafeRawBufferPointer? {
    UnsafeRawBufferPointer(start: UnsafeRawPointer(words), count: wordCount * 8)
  }

  init(
    cpuCount: Int, pageWordCount: Int = 512, pageCount: Int,
    requiresProtectionKeyAdmission: Bool = false
  ) {
    self.cpuCount = cpuCount
    self.pageWordCount = pageWordCount
    self.requiresProtectionKeyAdmission = requiresProtectionKeyAdmission
    wordCount = pageWordCount * pageCount
    words = .allocate(capacity: wordCount)
    words.initialize(repeating: 0, count: wordCount)
    cpus = .allocate(capacity: cpuCount)
    cpus.initialize(repeating: CPU(), count: cpuCount)
  }

  deinit {
    words.deallocate()
    cpus.deallocate()
  }

  func run<R>(cpu: Int, _ body: () throws -> R) rethrows -> R {
    let before = pthread_getspecific(Self.key)
    pthread_setspecific(Self.key, UnsafeRawPointer(bitPattern: cpu + 1))
    defer { pthread_setspecific(Self.key, before) }
    return try body()
  }

  private var cpu: Int? {
    guard let value = pthread_getspecific(Self.key) else { return nil }
    return Int(bitPattern: value) - 1
  }

  var interruptsMasked: Bool { cpu.map { cpus[$0].maskDepth > 0 } ?? false }
  var aliasOpen: Bool { cpu.map { cpus[$0].aliasPage != nil } ?? false }

  func currentCPU() -> Int? { cpu }

  func maskInterrupts() -> Int {
    guard let cpu else { return 0 }
    let before = cpus[cpu].maskDepth
    cpus[cpu].maskDepth = before + 1
    return before
  }

  func restoreInterrupts(_ state: Int) {
    guard let cpu else { return }
    cpus[cpu].maskDepth = state
  }

  func spinPause() { sched_yield() }

  func load(_ word: Int) -> UInt64 {
    whileLoading?(word)
    guard word >= 0, word < wordCount else { return 0 }
    return UnsafeAtomicWord.load(words + word)
  }

  func openAlias(forWord word: Int) -> Bool {
    guard let cpu, cpus[cpu].maskDepth > 0, cpus[cpu].aliasPage == nil, word >= 0,
      word < wordCount
    else { return false }
    cpus[cpu].aliasPage = word / pageWordCount
    whileAliasOpens?()
    return true
  }

  func store(_ word: Int, _ value: UInt64) -> Bool {
    guard let cpu, cpus[cpu].maskDepth > 0, word >= 0, word < wordCount,
      cpus[cpu].aliasPage == word / pageWordCount
    else {
      counterLock.lock()
      refusedStores += 1
      counterLock.unlock()
      return false
    }
    whileStoring?(word, value)
    UnsafeAtomicWord.store(words + word, value)
    return true
  }

  func closeAlias() -> Bool {
    guard let cpu, cpus[cpu].aliasPage != nil, !closeFails else { return false }
    cpus[cpu].aliasPage = nil
    return true
  }

  /// Test-only corruption of the protected words, outside the security gate.
  func forceStore(_ word: Int, _ value: UInt64) {
    guard word >= 0, word < wordCount else { return }
    UnsafeAtomicWord.store(words + word, value)
  }
}

/// A port forwarding every operation but the protected-run proof, for
/// fail-closed admission tests: without the run's byte interval the
/// storage memory-shape proof cannot be made.
struct RunlessPort: ProtectedMemoryPort {
  let base: ModelPort
  var cpuCount: Int { base.cpuCount }
  var pageWordCount: Int { base.pageWordCount }
  var wordCount: Int { base.wordCount }
  var requiresProtectionKeyAdmission: Bool { base.requiresProtectionKeyAdmission }
  var protectedRunBytes: UnsafeRawBufferPointer? { nil }
  func currentCPU() -> Int? { base.currentCPU() }
  func maskInterrupts() -> Int { base.maskInterrupts() }
  func restoreInterrupts(_ state: Int) { base.restoreInterrupts(state) }
  func spinPause() { base.spinPause() }
  func load(_ word: Int) -> UInt64 { base.load(word) }
  func openAlias(forWord word: Int) -> Bool { base.openAlias(forWord: word) }
  func store(_ word: Int, _ value: UInt64) -> Bool { base.store(word, value) }
  func closeAlias() -> Bool { base.closeAlias() }
}

/// Word access that another thread may race with, as the read-only mapping
/// is read while another CPU stores through its alias.
enum UnsafeAtomicWord {
  static func load(_ pointer: UnsafeMutablePointer<UInt64>) -> UInt64 {
    UnsafeRawPointer(pointer).loadUnaligned(as: UInt64.self)
  }
  static func store(_ pointer: UnsafeMutablePointer<UInt64>, _ value: UInt64) {
    pointer.pointee = value
  }
}

let resourceLayout = ResourceRightsDirectoryLayout(slotCount: 8, kindCount: 4, maximumRights: 0xff)!

/// A port and protected data over it, with the pinned kernel memory the
/// data needs, freed with the fixture.
final class Fixture: @unchecked Sendable {
  let port: ModelPort
  let data: KernelProtectedData<ModelPort>
  private let state: UnsafeMutablePointer<ProtectedDataState>
  private let imageLinks: UnsafeMutableBufferPointer<UInt32>
  private let processLinks: UnsafeMutableBufferPointer<UInt32>
  private let writers: UnsafeMutableBufferPointer<GatedWriter>

  init?(
    cpus: Int = 1, images: Int = 4, processes: Int = 4, pageWordCount: Int = 512,
    pageTablePages: Int = 0, revocationPages: Int = 0, trustRoots: Int = 0,
    pageTableFormat: ProtectedPageTableFormat? = nil
  ) {
    guard
      let layout = ProtectedDataLayout(
        imageCapacity: images, processCapacity: processes, pageWordCount: pageWordCount,
        pageTablePageCount: pageTablePages, revocationPageCount: revocationPages,
        trustRootCapacity: trustRoots)
    else { return nil }
    port = ModelPort(
      cpuCount: cpus, pageWordCount: pageWordCount, pageCount: layout.wordCount / pageWordCount)
    state = .allocate(capacity: 1)
    imageLinks = .allocate(capacity: images + 1)
    processLinks = .allocate(capacity: processes + 1)
    writers = .allocate(capacity: cpus)
    guard
      let data = KernelProtectedData(
        port: port, resources: resourceLayout, state: state, imageLinks: imageLinks,
        processLinks: processLinks, writers: writers, pageTablePageCount: pageTablePages,
        revocationPageCount: revocationPages, trustRootCapacity: trustRoots,
        pageTableFormat: pageTableFormat)
    else {
      state.deallocate()
      imageLinks.deallocate()
      processLinks.deallocate()
      writers.deallocate()
      return nil
    }
    self.data = data
    owns = true
  }

  /// Test-only input bytes overlapping the protected-data lock state.
  var inputOverlappingControlMemory: UnsafeRawBufferPointer {
    UnsafeRawBufferPointer(start: UnsafeRawPointer(state), count: 8)
  }

  /// Test-only naturally aligned base addresses of every protected-data
  /// control memory region: the lock state, the per-CPU writers and the
  /// free-chain backing of both record tables.
  var controlMemoryBases: [UInt64] {
    var bases = [UInt64(UInt(bitPattern: UnsafeRawPointer(state)))]
    if let writersBase = writers.baseAddress {
      bases.append(UInt64(UInt(bitPattern: UnsafeRawPointer(writersBase))))
    }
    if let imageBase = imageLinks.baseAddress {
      bases.append(UInt64(UInt(bitPattern: UnsafeRawPointer(imageBase))))
    }
    if let processBase = processLinks.baseAddress {
      bases.append(UInt64(UInt(bitPattern: UnsafeRawPointer(processBase))))
    }
    return bases
  }

  private var owns = false

  deinit {
    guard owns else { return }
    state.deinitialize(count: 1)
    state.deallocate()
    imageLinks.deallocate()
    processLinks.deallocate()
    writers.deallocate()
  }
}

func identity(_ n: UInt64) -> CodeSigningIdentity { CodeSigningIdentity(n, 2, 3, 4) }
