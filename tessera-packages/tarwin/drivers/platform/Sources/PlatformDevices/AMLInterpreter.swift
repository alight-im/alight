// The AML interpreter. Loading a definition block is executing its top-level
// term list with the namespace root as scope; evaluating an object runs its
// method (or reads its value) the same way.

struct AMLCode {
  let table: Int
  var at: Int
  let end: Int
}

enum AMLFlow {
  case normal, breakLoop, continueLoop
  case returned(AMLValue)
}

final class AMLFrame {
  let id: Int
  let table: Int
  let integerBytes: Int
  let isMethod: Bool
  var scope: String
  var locals = [AMLValue](repeating: .uninitialized, count: 8)
  var arguments = [AMLValue](repeating: .uninitialized, count: 7)
  var flow = AMLFlow.normal
  var created: [String] = []
  var depth: Int
  init(id: Int, table: Int, integerBytes: Int, isMethod: Bool, scope: String, depth: Int) {
    self.id = id
    self.table = table
    self.integerBytes = integerBytes
    self.isMethod = isMethod
    self.scope = scope
    self.depth = depth
  }
  func mask(_ value: UInt64) -> UInt64 { integerBytes == 4 ? value & 0xffff_ffff : value }
  var ones: AMLValue { .integer(mask(~0)) }
}

public final class AMLNamespace {
  let host: any AMLHost
  var tables: [[UInt8]] = []
  var tableIntegerBytes: [Int] = []
  /// Whether a table whose handle firmware may still hold is in the namespace.
  var tableActive: [Bool] = []
  /// Generations distinguish a reused table slot in the private
  /// `DdbHandle`; pins keep the bytes of a table alive while one of its
  /// methods is still running, even if that method unloaded the table.
  var tableGenerations: [UInt64] = []
  var tablePins: [Int] = []
  var freeTableSlots: [Int] = []
  /// The objects each definition block introduced, in the order it
  /// introduced them. Only objects a block introduces while it is loaded
  /// belong to it; names a method makes are method temporaries, as they
  /// already were.
  var tableObjects: [[String]] = []
  var objects: [String: AMLObject] = [:]
  var childNames: [String: [String]] = [:]
  var steps = 0
  var waitedMicroseconds: UInt64 = 0
  var frames = 0
  /// How deep term evaluation and reference chasing currently are; both are
  /// native recursion and are bounded so hostile nesting cannot exhaust the
  /// stack.
  var nesting = 0
  /// Tables `DataTableRegion` opened.
  var dataTables: [[UInt8]] = []
  var notifications: [AMLNotification] = []
  var notificationsLost = false
  /// Devices whose `_INI` has run and has not been followed by an absence.
  var initialized: Set<String> = []
  var systemBusInitialized = false
  /// What a buffer-protocol field answered to the store in progress; it is
  /// the value of that `Store`.
  var transactionAnswer: AMLValue?

  /// The one AML thread's mutex ordering state while the interpreter is
  /// entered. The list is most-recently acquired first, matching ACPICA's
  /// thread list; original levels are needed to restore ordering when several
  /// mutexes share one sync level but are released out of order.
  var currentMutexSyncLevel: UInt8 = 0
  var acquiredMutexes: [String] = []
  var mutexOriginalSyncLevels: [String: UInt8] = [:]

  public init(host: any AMLHost = AMLIsolatedHost()) {
    self.host = host
    objects["\\"] = .scope
    for name in ["_GPE", "_PR_", "_SB_", "_SI_", "_TZ_"] { define("\\" + name, .scope) }
    define("\\_OSI", .interfaceQuery)
    define("\\_OS_", .value(.string(Array("Microsoft Windows NT".utf8))))
    define("\\_REV", .value(.integer(2)))
    define("\\_GL_", .mutex(syncLevel: 0, held: 0))
  }

  // MARK: Public surface

  /// Loads a DSDT or SSDT (the whole table, header included). Objects defined
  /// before a failure stay in the namespace.
  public func load(table: [UInt8]) -> Result<Void, AMLError> {
    steps = 0
    waitedMicroseconds = 0
    forceReleaseMutexes()
    defer { forceReleaseMutexes() }
    do throws(AMLError) {
      _ = try loadBlock(table, scope: "\\", depth: 0, anySignature: false)
      return .success(())
    } catch {
      return .failure(error)
    }
  }

  /// Checks a definition block and executes it with `scope` as its root.
  private func loadBlock(_ table: [UInt8], scope: String, depth: Int, anySignature: Bool)
    throws(AMLError) -> Int
  {
    guard table.count >= 36, tables.count < AMLLimits.tables else { throw .notADefinitionBlock }
    let length = Int(amlInteger(table[4..<8]))
    let signature = Array(table[0..<4])
    guard length >= 36, length <= table.count,
      anySignature || signature == Array("DSDT".utf8) || signature == Array("SSDT".utf8),
      table[0..<length].reduce(UInt8(0), &+) == 0
    else { throw .notADefinitionBlock }
    let index: Int
    if let reused = freeTableSlots.popLast() {
      index = reused
      tables[index] = Array(table[0..<length])
      tableIntegerBytes[index] = table[8] >= 2 ? 8 : 4
      tableActive[index] = true
      tableObjects[index] = []
      tableGenerations[index] = tableGenerations[index] &+ 1
      if tableGenerations[index] == 0 { tableGenerations[index] = 1 }
    } else {
      index = tables.count
      tables.append(Array(table[0..<length]))
      tableIntegerBytes.append(table[8] >= 2 ? 8 : 4)
      tableActive.append(true)
      tableGenerations.append(1)
      tablePins.append(0)
      tableObjects.append([])
    }
    let frame = newFrame(table: index, isMethod: false, scope: scope, depth: depth)
    var code = AMLCode(table: index, at: 36, end: length)
    try run(&code, frame)
    return index
  }

  /// A definition block loaded by firmware itself (`Load`, `LoadTable`),
  /// charged to the evaluation that asked for it. Its table number when it
  /// loaded whole.
  private func loadNested(_ table: [UInt8], scope: String, _ frame: AMLFrame) throws(AMLError)
    -> Int?
  {
    guard frame.depth < AMLLimits.callDepth else { throw .limit }
    do throws(AMLError) {
      return try loadBlock(table, scope: scope, depth: frame.depth + 1, anySignature: true)
    } catch {
      // Running out of budget ends the evaluation; a table that is broken
      // or fails part way is reported to the firmware that loaded it.
      if error == .limit { throw error }
      return nil
    }
  }

  /// Performs one firmware wait and charges it to this evaluation's time
  /// budget. A zero-length wait is exactly a no-op, so it needs no clock.
  private func wait(microseconds: UInt64) throws(AMLError) {
    guard microseconds != 0 else { return }
    let (total, overflow) = waitedMicroseconds.addingReportingOverflow(microseconds)
    guard !overflow, total <= AMLLimits.waitMicroseconds else { throw .limit }
    guard host.wait(microseconds: microseconds) else { throw .waitRefused }
    waitedMicroseconds = total
  }

  /// The notifications firmware issued since they were last taken, oldest
  /// first, and whether more arrived than could be held.
  public func takeNotifications() -> (notifications: [AMLNotification], lost: Bool) {
    defer {
      notifications = []
      notificationsLost = false
    }
    return (notifications, notificationsLost)
  }

  /// Evaluates the object at an absolute path (`\_SB_.PCI0._STA`): a method
  /// is run with `arguments`, anything else is read.
  public func evaluate(_ path: String, arguments: [AMLValue] = []) -> Result<AMLValue, AMLError> {
    steps = 0
    waitedMicroseconds = 0
    forceReleaseMutexes()
    defer { forceReleaseMutexes() }
    do throws(AMLError) {
      guard let object = lookup(path) else { throw AMLError.undefined(path) }
      switch object.object {
      case .method, .interfaceQuery:
        return .success(
          try invoke(
            object.path, arguments, depth: 0, integerBytes: tableIntegerBytes.first ?? 8))
      default: break
      }
      let frame = newFrame(table: 0, isMethod: false, scope: "\\", depth: 0)
      return .success(try readObject(object.path, frame))
    } catch {
      return .failure(error)
    }
  }

  /// The names directly below `path`, in definition order.
  public func children(of path: String) -> [String] {
    (childNames[path] ?? []).map { amlJoin(path, $0) }
  }

  public func kind(of path: String) -> AMLObjectKind? {
    guard let found = lookup(path) else { return nil }
    switch found.object {
    case .value: return .value
    case .method, .interfaceQuery: return .method
    case .scope: return .scope
    case .device: return .device
    case .processor: return .processor
    case .powerResource: return .powerResource
    case .thermalZone: return .thermalZone
    case .mutex: return .mutex
    case .event: return .event
    case .region, .dataRegion: return .region
    case .field: return .field
    case .bufferField: return .bufferField
    case .alias: return nil
    }
  }

  // MARK: Namespace

  private func newFrame(table: Int, isMethod: Bool, scope: String, depth: Int) -> AMLFrame {
    frames += 1
    let bytes = table < tableIntegerBytes.count ? tableIntegerBytes[table] : 8
    return AMLFrame(
      id: frames, table: table, integerBytes: bytes, isMethod: isMethod, scope: scope,
      depth: depth)
  }

  private func define(_ path: String, _ object: AMLObject) {
    guard objects[path] == nil, let parent = amlParent(path) else { return }
    objects[path] = object
    childNames[parent, default: []].append(String(path.suffix(4)))
  }

  private func create(_ path: String, _ object: AMLObject, _ frame: AMLFrame) throws(AMLError) {
    guard let parent = amlParent(path), objects[parent] != nil else {
      throw .undefined(path)
    }
    guard objects.count < AMLLimits.objects else { throw .limit }
    let isNew = objects[path] == nil
    if isNew, frame.isMethod { frame.created.append(path) }
    if isNew, !frame.isMethod, tableObjects.indices.contains(frame.table) {
      tableObjects[frame.table].append(path)
    }
    define(path, object)
  }

  private func remove(_ path: String) {
    guard objects.removeValue(forKey: path) != nil, let parent = amlParent(path) else { return }
    let segment = String(path.suffix(4))
    childNames[parent]?.removeAll { $0 == segment }
    childNames[path] = nil
  }

  private func removeTree(_ path: String) {
    for child in childNames[path] ?? [] { removeTree(amlJoin(path, child)) }
    remove(path)
  }

  /// The private value of a `DdbHandle`. Firmware cannot confuse it with
  /// an integer because it is a distinct AML value, and the generation
  /// keeps a copied handle stale when its table slot is reused.
  private func definitionBlockHandle(_ index: Int) -> AMLValue {
    .definitionBlock(AMLDefinitionBlockHandle(slot: index, generation: tableGenerations[index]))
  }

  private func releaseTable(_ index: Int) {
    tables[index] = []
    tableIntegerBytes[index] = 8
    tableObjects[index] = []
    freeTableSlots.append(index)
  }

  /// Removes every object a dynamically loaded block introduced, together
  /// with anything later tables put below those objects: a namespace node
  /// cannot outlive the node above it. The bytes are released at once unless
  /// a method of the block is still running; its frame holds the last pin.
  private func unloadDefinitionBlock(_ handle: AMLDefinitionBlockHandle) throws(AMLError) {
    let index = handle.slot
    guard tables.indices.contains(index), tableActive[index],
      tableGenerations[index] == handle.generation
    else { throw .type }
    tableActive[index] = false
    for path in tableObjects[index].reversed() { removeTree(path) }
    if tablePins[index] == 0 { releaseTable(index) }
  }

  private func lookup(_ path: String) -> (path: String, object: AMLObject)? {
    var path = path
    for _ in 0..<8 {
      guard let object = objects[path] else { return nil }
      guard case .alias(let target) = object else { return (path, object) }
      path = target
    }
    return nil
  }

  /// Where a name being declared goes; no search.
  private func declared(_ name: AMLName, _ scope: String) -> String {
    var base = name.rooted ? "\\" : scope
    for _ in 0..<name.ups { base = amlParent(base) ?? "\\" }
    for segment in name.segments { base = amlJoin(base, segment) }
    return base
  }

  /// An existing object by the ACPI search rules: a lone segment is looked
  /// for in the scope and then in each enclosing scope.
  private func resolve(_ name: AMLName, _ scope: String) -> String? {
    if !name.rooted, name.ups == 0, name.segments.count == 1 {
      var at: String? = scope
      while let here = at {
        let path = amlJoin(here, name.segments[0])
        if let found = lookup(path) { return found.path }
        at = amlParent(here)
      }
      return nil
    }
    return lookup(declared(name, scope))?.path
  }

  // MARK: Decoding

  private func tick() throws(AMLError) {
    steps += 1
    if steps > AMLLimits.steps { throw .limit }
  }

  private func byte(_ code: inout AMLCode) throws(AMLError) -> UInt8 {
    guard code.at < code.end else { throw .malformed(at: code.at) }
    code.at += 1
    return tables[code.table][code.at - 1]
  }

  private func peek(_ code: AMLCode) -> UInt8? {
    code.at < code.end ? tables[code.table][code.at] : nil
  }

  private func fixed(_ code: inout AMLCode, _ count: Int) throws(AMLError) -> UInt64 {
    guard code.end - code.at >= count else { throw .malformed(at: code.at) }
    let value = amlInteger(tables[code.table][code.at..<code.at + count])
    code.at += count
    return value
  }

  /// A package length; returns the offset one past the package.
  private func package(_ code: inout AMLCode) throws(AMLError) -> Int {
    let start = code.at
    let lead = try byte(&code)
    var length = Int(lead & 0x3f)
    let more = Int(lead >> 6)
    if more > 0 {
      length = Int(lead & 0x0f)
      for index in 0..<more { length |= Int(try byte(&code)) << (4 + 8 * index) }
    }
    let end = start + length
    guard end >= code.at, end <= code.end else { throw .malformed(at: start) }
    return end
  }

  private static func leads(_ byte: UInt8) -> Bool {
    byte == 0x5f || (byte >= 0x41 && byte <= 0x5a)
  }
  private static func startsName(_ byte: UInt8) -> Bool {
    leads(byte) || byte == 0x5c || byte == 0x5e || byte == 0x2e || byte == 0x2f
  }

  private func segment(_ code: inout AMLCode) throws(AMLError) -> String {
    guard code.end - code.at >= 4 else { throw .malformed(at: code.at) }
    let bytes = tables[code.table][code.at..<code.at + 4]
    guard Self.leads(bytes[bytes.startIndex]),
      bytes.allSatisfy({ Self.leads($0) || ($0 >= 0x30 && $0 <= 0x39) })
    else { throw .malformed(at: code.at) }
    code.at += 4
    return String(decoding: bytes, as: UTF8.self)
  }

  private func name(_ code: inout AMLCode) throws(AMLError) -> AMLName {
    var name = AMLName()
    if peek(code) == 0x5c {
      name.rooted = true
      code.at += 1
    } else {
      while peek(code) == 0x5e {
        name.ups += 1
        code.at += 1
      }
    }
    switch peek(code) {
    case 0x00: code.at += 1
    case 0x2e:
      code.at += 1
      name.segments = [try segment(&code), try segment(&code)]
    case 0x2f:
      code.at += 1
      let count = Int(try byte(&code))
      for _ in 0..<count { name.segments.append(try segment(&code)) }
    default: name.segments = [try segment(&code)]
    }
    return name
  }

  /// A name written as text (`\\_SB_.PCI0`, `^ABCD`), as `DerefOf` and
  /// `LoadTable` take one.
  private func parseName(_ characters: [UInt8]) -> AMLName? {
    var parsed = AMLName()
    var rest = characters[...]
    if rest.first == 0x5c {
      parsed.rooted = true
      rest = rest.dropFirst()
    }
    while rest.first == 0x5e {
      parsed.ups += 1
      rest = rest.dropFirst()
    }
    guard !rest.isEmpty else { return parsed }
    for part in rest.split(separator: 0x2e, omittingEmptySubsequences: false) {
      guard (1...4).contains(part.count), Self.leads(part[part.startIndex]),
        part.allSatisfy({ Self.leads($0) || ($0 >= 0x30 && $0 <= 0x39) })
      else { return nil }
      // A short segment is written without its trailing underscores.
      let padded = Array(part) + [UInt8](repeating: 0x5f, count: 4 - part.count)
      parsed.segments.append(String(decoding: padded, as: UTF8.self))
    }
    return parsed
  }

  private func text(_ name: AMLName) -> String {
    (name.rooted ? "\\" : String(repeating: "^", count: name.ups))
      + name.segments.joined(separator: ".")
  }

  // MARK: Conversions

  private func integer(_ value: AMLValue, _ frame: AMLFrame) throws(AMLError) -> UInt64 {
    switch value {
    case .integer(let number): return frame.mask(number)
    case .buffer(let bytes): return frame.mask(amlInteger(bytes))
    case .string(let digits):
      var number: UInt64 = 0
      for digit in digits.prefix(frame.integerBytes * 2) {
        guard let nibble = Character(Unicode.Scalar(digit)).hexDigitValue else { break }
        number = number << 4 | UInt64(nibble)
      }
      return frame.mask(number)
    case .reference(let target): return try integer(try read(target, frame), frame)
    default: throw .type
    }
  }

  private func integer(_ code: inout AMLCode, _ frame: AMLFrame) throws(AMLError) -> UInt64 {
    try integer(try term(&code, frame), frame)
  }

  private func bytes(_ value: AMLValue, _ frame: AMLFrame) throws(AMLError) -> [UInt8] {
    switch value {
    case .integer(let number): return amlBytes(number, count: frame.integerBytes)
    case .buffer(let bytes): return bytes
    case .string(let characters): return characters + [0]
    default: throw .type
    }
  }

  private static func hex(_ value: UInt64, digits: Int) -> [UInt8] {
    let table = Array("0123456789ABCDEF".utf8)
    return (0..<digits).map { table[Int(value >> UInt64(4 * (digits - 1 - $0)) & 0xf)] }
  }

  private func string(_ value: AMLValue, _ frame: AMLFrame, decimal: Bool) throws(AMLError)
    -> [UInt8]
  {
    switch value {
    case .string(let characters): return characters
    case .integer(let number):
      return decimal
        ? Array(String(frame.mask(number)).utf8)
        : Self.hex(frame.mask(number), digits: frame.integerBytes * 2)
    case .buffer(let bytes):
      var out = [UInt8]()
      for (index, byte) in bytes.enumerated() {
        if index > 0 { out.append(decimal ? 0x2c : 0x20) }
        out += decimal ? Array(String(byte).utf8) : Self.hex(UInt64(byte), digits: 2)
      }
      return out
    default: throw .type
    }
  }

  /// What `Store` does when the destination already holds a typed value.
  private func coerce(_ value: AMLValue, like old: AMLValue, _ frame: AMLFrame) throws(AMLError)
    -> AMLValue
  {
    switch (old, value) {
    case (.integer, .buffer), (.integer, .string): return .integer(try integer(value, frame))
    case (.buffer, .integer), (.buffer, .string): return .buffer(try bytes(value, frame))
    case (.string, .integer), (.string, .buffer):
      return .string(try string(value, frame, decimal: false))
    default: return value
    }
  }

  private func bounded(_ value: AMLValue) throws(AMLError) -> AMLValue {
    switch value {
    case .buffer(let bytes), .string(let bytes):
      if bytes.count > AMLLimits.objectBytes { throw .limit }
    case .package(let elements):
      if elements.count > AMLLimits.packageElements { throw .limit }
    default: break
    }
    return value
  }

  /// Bounds how deeply packages nest, and charges the walk to the step
  /// budget: a package put inside a package in a loop would otherwise grow
  /// a value whose release recurses once per level.
  private func charge(_ value: AMLValue, depth: Int) throws(AMLError) {
    guard case .package(let elements) = value else { return }
    guard depth < AMLLimits.packageDepth else { throw .limit }
    for element in elements {
      if case .package = element {
        try tick()
        try charge(element, depth: depth + 1)
      }
    }
  }

  // MARK: Reading and storing

  func readObject(_ path: String, _ frame: AMLFrame) throws(AMLError) -> AMLValue {
    guard let found = lookup(path) else { throw .undefined(path) }
    switch found.object {
    case .value(let value): return value
    case .field(let field): return try readField(field, frame)
    case .bufferField(let source, let owner, let bit, let bits):
      guard owner == 0 || owner == frame.id else { throw .unsupported(opcode: 0x5b13) }
      guard case .buffer(let bytes) = try read(source, frame),
        bit + UInt64(bits) <= UInt64(bytes.count) * 8
      else { throw .type }
      let part = amlExtract(bytes, bit: bit, count: bits)
      return bits <= frame.integerBytes * 8 ? .integer(amlInteger(part)) : .buffer(part)
    case .method:
      return try invoke(found.path, [], depth: frame.depth + 1, integerBytes: frame.integerBytes)
    default: return .reference(.name(found.path))
    }
  }

  private func read(_ target: AMLTarget, _ frame: AMLFrame) throws(AMLError) -> AMLValue {
    nesting += 1
    defer { nesting -= 1 }
    guard nesting <= AMLLimits.nesting else { throw .limit }
    switch target {
    case .none, .debug: return .uninitialized
    case .local(let index): return frame.locals[index]
    case .argument(let index): return frame.arguments[index]
    case .name(let path): return try readObject(path, frame)
    case .index(let inner, let index):
      var container = try read(inner, frame)
      if case .reference(let deeper) = container { container = try read(deeper, frame) }
      switch container {
      case .package(let elements):
        guard index < elements.count else { throw .type }
        return elements[index]
      case .buffer(let bytes), .string(let bytes):
        guard index < bytes.count else { throw .type }
        return .integer(UInt64(bytes[index]))
      default: throw .type
      }
    }
  }

  private func write(_ value: AMLValue, _ target: AMLTarget, _ frame: AMLFrame, convert: Bool)
    throws(AMLError)
  {
    nesting += 1
    defer { nesting -= 1 }
    guard nesting <= AMLLimits.nesting else { throw .limit }
    switch target {
    case .none, .debug: return
    case .local(let index): frame.locals[index] = value
    case .argument(let index):
      if convert, case .reference(let through) = frame.arguments[index] {
        try write(value, through, frame, convert: true)
      } else {
        frame.arguments[index] = value
      }
    case .name(let path):
      guard let found = lookup(path) else { throw .undefined(path) }
      switch found.object {
      case .value(let old):
        objects[found.path] = .value(convert ? try coerce(value, like: old, frame) : value)
      case .field(let field):
        if let space = exchangeSpace(field) {
          guard case .buffer(let sent) = value else { throw .type }
          transactionAnswer = try exchange(field, space, sent: sent, frame)
        } else {
          try writeField(field, try bytes(value, frame), frame)
        }
      case .bufferField(let source, let owner, let bit, let bits):
        guard owner == 0 || owner == frame.id else { throw .unsupported(opcode: 0x5b13) }
        guard case .buffer(var buffer) = try read(source, frame),
          bit + UInt64(bits) <= UInt64(buffer.count) * 8
        else { throw .type }
        amlInsert(try bytes(value, frame), into: &buffer, bit: bit, count: bits)
        try write(.buffer(buffer), source, frame, convert: false)
      default: throw .type
      }
    case .index(let inner, let index):
      var container = try read(inner, frame)
      if case .reference(let deeper) = container {
        try write(value, .index(deeper, index), frame, convert: convert)
        return
      }
      switch container {
      case .package(var elements):
        guard index < elements.count else { throw .type }
        try charge(value, depth: 1)
        elements[index] = value
        container = .package(elements)
      case .buffer(var buffer):
        guard index < buffer.count else { throw .type }
        buffer[index] = UInt8(truncatingIfNeeded: try integer(value, frame))
        container = .buffer(buffer)
      default: throw .type
      }
      try write(container, inner, frame, convert: false)
    }
  }

  /// The namespace path a synchronization-object operand names. Passing the
  /// object by reference through a local or argument is equivalent to naming
  /// it; anything else is a type error.
  private func objectPath(_ target: AMLTarget, _ frame: AMLFrame) throws(AMLError) -> String {
    var current = target
    for _ in 0..<8 {
      switch current {
      case .name(let path):
        guard let found = lookup(path) else { throw .undefined(path) }
        return found.path
      case .local, .argument:
        guard case .reference(let inner) = try read(current, frame) else { throw .type }
        current = inner
      case .none, .debug, .index:
        throw .type
      }
    }
    throw .limit
  }

  private func eventObject(_ target: AMLTarget, _ frame: AMLFrame) throws(AMLError) -> String {
    let path = try objectPath(target, frame)
    guard case .event = lookup(path)?.object else { throw .type }
    return path
  }

  private func mutexObject(_ target: AMLTarget, _ frame: AMLFrame) throws(AMLError) -> String {
    let path = try objectPath(target, frame)
    guard case .mutex = lookup(path)?.object else { throw .type }
    return path
  }

  /// Removes a first acquisition from the thread's list. As in ACPICA, the
  /// original level of a mutex released out of order migrates to the next
  /// older acquisition so the final release restores the right level.
  private func unlinkMutex(_ path: String) {
    guard let index = acquiredMutexes.firstIndex(of: path) else { return }
    if index + 1 < acquiredMutexes.count, let original = mutexOriginalSyncLevels[path] {
      mutexOriginalSyncLevels[acquiredMutexes[index + 1]] = original
    }
    acquiredMutexes.remove(at: index)
    mutexOriginalSyncLevels[path] = nil
  }

  /// A thread that leaves the interpreter cannot keep firmware mutexes. This
  /// is not a nested-method boundary: methods called under one public
  /// evaluation intentionally share the same acquisition list.
  private func forceReleaseMutexes() {
    for path in acquiredMutexes {
      guard case .mutex(let level, _) = objects[path] else { continue }
      objects[path] = .mutex(syncLevel: level, held: 0)
    }
    acquiredMutexes = []
    mutexOriginalSyncLevels = [:]
    currentMutexSyncLevel = 0
  }

  // MARK: Fields

  private func regionUnit(_ path: String, _ index: UInt64, _ access: Int) throws(AMLError)
    -> UInt64
  {
    switch lookup(path)?.object {
    case .region(let space, let base, let length)?:
      guard index < length / UInt64(access),
        let value = host.read(
          space: space, region: path, address: base &+ index * UInt64(access), bytes: access)
      else { throw .regionRefused(path) }
      return value
    case .dataRegion(let table)?:
      let bytes = dataTables[table]
      guard index < UInt64(bytes.count / access) else { throw .regionRefused(path) }
      let at = Int(index) * access
      return amlInteger(bytes[at..<at + access])
    default: throw .regionRefused(path)
    }
  }

  private func setRegionUnit(_ path: String, _ index: UInt64, _ access: Int, _ value: UInt64)
    throws(AMLError)
  {
    // A firmware table is read-only.
    guard case .region(let space, let base, let length)? = lookup(path)?.object,
      index < length / UInt64(access),
      host.write(
        space: space, region: path, address: base &+ index * UInt64(access), bytes: access,
        value: value)
    else { throw .regionRefused(path) }
  }

  private func unit(_ field: AMLField, _ index: UInt64, _ frame: AMLFrame) throws(AMLError)
    -> UInt64
  {
    switch field.backing {
    case .region(let path):
      return try regionUnit(path, index, field.access)
    case .bank(let path, let selector, let value):
      try write(.integer(value), .name(selector), frame, convert: true)
      return try regionUnit(path, index, field.access)
    case .index(let selector, let data):
      try write(
        .integer(index * UInt64(field.access)), .name(selector), frame, convert: true)
      return try integer(try readObject(data, frame), frame)
    }
  }

  private func setUnit(_ field: AMLField, _ index: UInt64, _ value: UInt64, _ frame: AMLFrame)
    throws(AMLError)
  {
    switch field.backing {
    case .region(let path):
      try setRegionUnit(path, index, field.access, value)
    case .bank(let path, let selector, let bank):
      try write(.integer(bank), .name(selector), frame, convert: true)
      try setRegionUnit(path, index, field.access, value)
    case .index(let selector, let data):
      try write(
        .integer(index * UInt64(field.access)), .name(selector), frame, convert: true)
      try write(.integer(value), .name(data), frame, convert: true)
    }
  }

  /// The definition block a `Load` operand names: a buffer, a field, or a
  /// region holding a table at its start.
  private func blockBytes(_ path: String, _ frame: AMLFrame) throws(AMLError) -> [UInt8] {
    guard let found = lookup(path) else { throw .undefined(path) }
    switch found.object {
    case .dataRegion(let table): return dataTables[table]
    case .region(_, _, let length):
      guard length >= 36 else { throw .type }
      var bytes = [UInt8]()
      for index in 0..<UInt64(8) { bytes.append(UInt8(try regionUnit(found.path, index, 1))) }
      let total = amlInteger(bytes[4..<8])
      guard total >= 36, total <= length, total <= UInt64(AMLLimits.objectBytes) else {
        throw .type
      }
      for index in 8..<total {
        try tick()
        bytes.append(UInt8(try regionUnit(found.path, index, 1)))
      }
      return bytes
    default:
      guard case .buffer(let bytes) = try readObject(found.path, frame) else { throw .type }
      return bytes
    }
  }

  // MARK: Connections

  private func regionOf(_ field: AMLField) -> (path: String, space: UInt8, base: UInt64)? {
    guard case .region(let path) = field.backing,
      case .region(let space, let base, _)? = lookup(path)?.object
    else { return nil }
    return (path, space, base)
  }

  /// The region of a field that exchanges whole buffers instead of storing
  /// bits, or nil for any other field.
  private func exchangeSpace(_ field: AMLField) -> (path: String, space: UInt8, base: UInt64)? {
    guard let region = regionOf(field) else { return nil }
    switch region.space {
    case AMLSpace.smBus, AMLSpace.ipmi, AMLSpace.genericSerialBus, AMLSpace.platformRuntime,
      AMLSpace.fixedHardware:
      return region
    default: return nil
    }
  }

  private func descriptor(_ field: AMLField, _ frame: AMLFrame) throws(AMLError) -> [UInt8] {
    switch field.connection {
    case nil: return []
    case .descriptor(let bytes)?: return bytes
    case .named(let path)?:
      guard case .buffer(let bytes) = try readObject(path, frame) else { throw .type }
      return bytes
    }
  }

  /// One transaction of a buffer-protocol field. `sent` is what firmware
  /// stored (nil on a read); the answer is the two-way buffer afterwards.
  private func exchange(
    _ field: AMLField, _ region: (path: String, space: UInt8, base: UInt64), sent: [UInt8]?,
    _ frame: AMLFrame
  ) throws(AMLError) -> AMLValue {
    try tick()
    guard
      let size = AMLSpace.transactionBytes(
        space: region.space, attribute: field.attribute, accessLength: field.accessLength)
    else { throw .regionRefused(region.path) }
    var buffer = [UInt8](repeating: 0, count: size)
    if let sent {
      for index in 0..<min(size, sent.count) { buffer[index] = sent[index] }
    }
    let transaction = AMLTransaction(
      space: region.space, region: region.path, connection: try descriptor(field, frame),
      command: region.base &+ field.bit / 8, attribute: field.attribute,
      accessLength: field.accessLength, isWrite: sent != nil)
    guard host.transact(transaction, buffer: &buffer), buffer.count <= AMLLimits.objectBytes
    else { throw .regionRefused(region.path) }
    return .buffer(buffer)
  }

  /// The region of a field that is pins of a GPIO connection.
  private func pinRegion(_ field: AMLField) -> String? {
    guard let region = regionOf(field), region.space == AMLSpace.generalPurposeIO else {
      return nil
    }
    return region.path
  }

  private func readField(_ field: AMLField, _ frame: AMLFrame) throws(AMLError) -> AMLValue {
    if let region = exchangeSpace(field) {
      return try exchange(field, region, sent: nil, frame)
    }
    if let region = pinRegion(field) {
      try tick()
      guard field.connection != nil, field.bits <= 64, field.pin <= UInt64(UInt16.max),
        let levels = host.readPins(
          region: region, connection: try descriptor(field, frame), first: Int(field.pin),
          count: field.bits)
      else { throw .regionRefused(region) }
      let kept = field.bits == 64 ? levels : levels & (UInt64(1) << UInt64(field.bits) - 1)
      return field.bits <= frame.integerBytes * 8
        ? .integer(kept) : .buffer(amlBytes(kept, count: 8))
    }
    var out = [UInt8](repeating: 0, count: (field.bits + 7) / 8)
    let unitBits = field.access * 8
    var done = 0
    while done < field.bits {
      try tick()
      let position = field.bit + UInt64(done)
      let shift = Int(position % UInt64(unitBits))
      let take = min(field.bits - done, unitBits - shift)
      let raw = try unit(field, position / UInt64(unitBits), frame) >> UInt64(shift)
      amlInsert(amlBytes(raw, count: 8), into: &out, bit: UInt64(done), count: take)
      done += take
    }
    return field.bits <= frame.integerBytes * 8 ? .integer(amlInteger(out)) : .buffer(out)
  }

  private func writeField(_ field: AMLField, _ value: [UInt8], _ frame: AMLFrame) throws(AMLError)
  {
    if let region = pinRegion(field) {
      try tick()
      let levels = amlInteger(
        amlExtract(value + [UInt8](repeating: 0, count: 8), bit: 0, count: min(field.bits, 64)))
      guard field.connection != nil, field.bits <= 64, field.pin <= UInt64(UInt16.max),
        host.writePins(
          region: region, connection: try descriptor(field, frame), first: Int(field.pin),
          count: field.bits, value: levels)
      else { throw .regionRefused(region) }
      return
    }
    var source = value
    let needed = (field.bits + 7) / 8
    if source.count < needed { source += [UInt8](repeating: 0, count: needed - source.count) }
    let unitBits = field.access * 8
    var done = 0
    while done < field.bits {
      try tick()
      let position = field.bit + UInt64(done)
      let shift = Int(position % UInt64(unitBits))
      let take = min(field.bits - done, unitBits - shift)
      let index = position / UInt64(unitBits)
      let part = amlInteger(amlExtract(source, bit: UInt64(done), count: take))
      var word: UInt64
      if take == unitBits {
        word = part
      } else {
        let mask = (UInt64(1) << UInt64(take) - 1) << UInt64(shift)
        switch field.update {
        case 1: word = unitBits == 64 ? ~0 : (UInt64(1) << UInt64(unitBits)) - 1
        case 2: word = 0
        default: word = try unit(field, index, frame)
        }
        word = word & ~mask | part << UInt64(shift)
      }
      try setUnit(field, index, word, frame)
      done += take
    }
  }

  private func fieldList(
    _ code: inout AMLCode, end: Int, flags: UInt8, backing: AMLField.Backing, _ frame: AMLFrame
  ) throws(AMLError) {
    var access = Self.accessBytes(flags)
    var bit: UInt64 = 0
    var attribute: UInt8 = 0
    var accessLength: UInt8 = 0
    var connection: AMLField.Connection?
    var connectedAt: UInt64 = 0
    var list = AMLCode(table: code.table, at: code.at, end: end)
    while list.at < list.end {
      try tick()
      switch peek(list) {
      case 0x00:
        list.at += 1
        let start = list.at
        bit += UInt64(try package(&list, lengthAt: start))
      case 0x01:
        list.at += 1
        access = Self.accessBytes(try byte(&list))
        attribute = try byte(&list)
        accessLength = 0
      case 0x03:
        list.at += 1
        access = Self.accessBytes(try byte(&list))
        attribute = try byte(&list)
        accessLength = try byte(&list)
      case 0x02:
        // A connection: the GPIO pins or the serial-bus device the fields
        // after it are reached through, as a resource descriptor given
        // here or in a named buffer.
        list.at += 1
        if peek(list) == 0x11 {
          list.at += 1
          let end = try package(&list)
          var size = 0
          if list.at < end {
            switch try byte(&list) {
            case 0x01: size = 1
            case 0x0a: size = Int(try fixed(&list, 1))
            case 0x0b: size = Int(try fixed(&list, 2))
            case 0x0c: size = Int(try fixed(&list, 4))
            default: break
            }
          }
          guard list.at <= end, size <= AMLLimits.connectionBytes else {
            throw .malformed(at: list.at)
          }
          var bytes = Array(tables[list.table][list.at..<min(end, list.at + size)])
          bytes += [UInt8](repeating: 0, count: size - bytes.count)
          connection = .descriptor(bytes)
          list.at = end
        } else {
          let named = try name(&list)
          guard let path = resolve(named, frame.scope) else { throw .undefined(text(named)) }
          connection = .named(path)
        }
        connectedAt = bit
      default:
        let segment = try segment(&list)
        let start = list.at
        let bits = try package(&list, lengthAt: start)
        guard bits > 0, bits <= AMLLimits.objectBytes * 8 else { throw .malformed(at: start) }
        try create(
          amlJoin(frame.scope, segment),
          .field(
            AMLField(
              backing: backing, connection: connection, attribute: attribute,
              accessLength: accessLength, pin: bit - connectedAt, bit: bit, bits: bits,
              access: access, update: flags >> 5 & 3)),
          frame)
        bit += UInt64(bits)
      }
    }
    code.at = end
  }

  /// A field element's bit count: a package-length encoding used as a number.
  private func package(_ code: inout AMLCode, lengthAt start: Int) throws(AMLError) -> Int {
    let lead = try byte(&code)
    var length = Int(lead & 0x3f)
    let more = Int(lead >> 6)
    if more > 0 {
      length = Int(lead & 0x0f)
      for index in 0..<more { length |= Int(try byte(&code)) << (4 + 8 * index) }
    }
    return length
  }

  private static func accessBytes(_ flags: UInt8) -> Int {
    switch flags & 0x0f {
    case 2: return 2
    case 3: return 4
    case 4: return 8
    default: return 1
    }
  }

  // MARK: Execution

  private func run(_ code: inout AMLCode, _ frame: AMLFrame) throws(AMLError) {
    while code.at < code.end {
      _ = try term(&code, frame)
      if case .normal = frame.flow { continue }
      return
    }
  }

  private func scoped(
    _ code: inout AMLCode, end: Int, scope: String, _ frame: AMLFrame
  ) throws(AMLError) {
    let outer = frame.scope
    frame.scope = scope
    var body = AMLCode(table: code.table, at: code.at, end: end)
    defer { frame.scope = outer }
    try run(&body, frame)
    code.at = end
  }

  private func invoke(
    _ path: String, _ arguments: [AMLValue], depth: Int, integerBytes: Int
  ) throws(AMLError) -> AMLValue {
    guard depth <= AMLLimits.callDepth else { throw .limit }
    guard let found = lookup(path) else { throw .undefined(path) }
    switch found.object {
    case .interfaceQuery:
      guard case .string(let name)? = arguments.first else { throw .type }
      // `_OSI` answers the integer constant Ones, whose width is the caller's
      // integer width just as the opcode's is. Narrow firmware must not see
      // bits it cannot represent.
      let ones: UInt64 = integerBytes == 4 ? 0xffff_ffff : ~0
      return .integer(host.supportsInterface(name) ? ones : 0)
    case .method(let table, let start, let end, _):
      let frame = newFrame(table: table, isMethod: true, scope: found.path, depth: depth)
      for (index, value) in arguments.prefix(7).enumerated() { frame.arguments[index] = value }
      var code = AMLCode(table: table, at: start, end: end)
      let pinned = tablePins.indices.contains(table)
      if pinned { tablePins[table] += 1 }
      defer {
        for name in frame.created.reversed() { remove(name) }
        if pinned {
          tablePins[table] -= 1
          if tablePins[table] == 0, !tableActive[table], !tables[table].isEmpty {
            releaseTable(table)
          }
        }
      }
      try run(&code, frame)
      if case .returned(let value) = frame.flow { return value }
      return .uninitialized
    default: throw .type
    }
  }

  /// A place to store to: the null name, a local, an argument, a named
  /// object, or a reference-producing expression.
  private func target(_ code: inout AMLCode, _ frame: AMLFrame, missing: Bool = false)
    throws(AMLError) -> AMLTarget?
  {
    guard let lead = peek(code) else { throw .malformed(at: code.at) }
    switch lead {
    case 0x00:
      code.at += 1
      return AMLTarget.none
    case 0x60...0x67:
      code.at += 1
      return .local(Int(lead - 0x60))
    case 0x68...0x6e:
      code.at += 1
      return .argument(Int(lead - 0x68))
    case 0x5b where code.at + 1 < code.end && tables[code.table][code.at + 1] == 0x31:
      code.at += 2
      return .debug
    case 0x71, 0x83, 0x88:
      let value = try term(&code, frame)
      guard case .reference(let target) = value else { throw .type }
      return target
    default:
      guard Self.startsName(lead) else { throw .malformed(at: code.at) }
      let name = try name(&code)
      if let path = resolve(name, frame.scope) { return .name(path) }
      if missing { return nil }
      throw .undefined(text(name))
    }
  }

  private func place(_ code: inout AMLCode, _ frame: AMLFrame) throws(AMLError) -> AMLTarget {
    try target(&code, frame)!
  }

  /// A local, argument or non-method name, taken as a place instead of being
  /// evaluated; nil (and nothing consumed) for any other operand.
  private func simplePlace(_ code: inout AMLCode, _ frame: AMLFrame) throws(AMLError)
    -> AMLTarget?
  {
    guard let lead = peek(code) else { throw .malformed(at: code.at) }
    if (0x60...0x6e).contains(lead) { return try place(&code, frame) }
    guard Self.startsName(lead) else { return nil }
    let start = code.at
    let name = try name(&code)
    if let path = resolve(name, frame.scope), let found = lookup(path) {
      switch found.object {
      case .method, .interfaceQuery: break
      default: return .name(path)
      }
    }
    code.at = start
    return nil
  }

  private func finish(_ value: AMLValue, _ code: inout AMLCode, _ frame: AMLFrame) throws(AMLError)
    -> AMLValue
  {
    let value = try bounded(value)
    try write(value, try place(&code, frame), frame, convert: true)
    return value
  }

  private func truth(_ condition: Bool, _ frame: AMLFrame) -> AMLValue {
    condition ? frame.ones : .integer(0)
  }

  private func compare(_ a: AMLValue, _ b: AMLValue, _ frame: AMLFrame) throws(AMLError) -> Int {
    switch a {
    case .string, .buffer:
      let left: [UInt8], right: [UInt8]
      if case .string = a {
        left = try string(a, frame, decimal: false)
        right = try string(b, frame, decimal: false)
      } else {
        left = try bytes(a, frame)
        right = try bytes(b, frame)
      }
      for (x, y) in zip(left, right) where x != y { return x < y ? -1 : 1 }
      return left.count == right.count ? 0 : left.count < right.count ? -1 : 1
    default:
      let left = try integer(a, frame), right = try integer(b, frame)
      return left == right ? 0 : left < right ? -1 : 1
    }
  }

  private func typeCode(_ target: AMLTarget, _ frame: AMLFrame) throws(AMLError) -> UInt64 {
    if case .name(let path) = target, let found = lookup(path) {
      switch found.object {
      case .value: break
      case .field: return 5
      case .device: return 6
      case .event: return 7
      case .method, .interfaceQuery: return 8
      case .mutex: return 9
      case .region, .dataRegion: return 10
      case .powerResource: return 11
      case .processor: return 12
      case .thermalZone: return 13
      case .bufferField: return 14
      case .scope, .alias: return 0
      }
    }
    var value = try read(target, frame)
    if case .reference(let inner) = value, inner != target { value = try read(inner, frame) }
    switch value {
    case .uninitialized, .reference: return 0
    case .integer: return 1
    case .string: return 2
    case .buffer: return 3
    case .package: return 4
    case .definitionBlock: return 15
    }
  }

  private func createBufferField(
    _ code: inout AMLCode, _ frame: AMLFrame, bits: Int?, bitIndexed: Bool, opcode: UInt16
  ) throws(AMLError) {
    guard let source = try simplePlace(&code, frame) else { throw .unsupported(opcode: opcode) }
    let index = try integer(&code, frame)
    let count = bits != nil ? UInt64(bits!) : try integer(&code, frame)
    let path = declared(try name(&code), frame.scope)
    guard count > 0, count <= UInt64(AMLLimits.objectBytes) * 8,
      index <= UInt64(AMLLimits.objectBytes) * 8
    else { throw .limit }
    var owner = 0
    switch source {
    case .local, .argument: owner = frame.id
    default: break
    }
    try create(
      path,
      .bufferField(
        source: source, frame: owner, bit: bitIndexed ? index : index * 8, bits: Int(count)),
      frame)
  }

  /// Executes one term and returns its value (`uninitialized` for a
  /// statement or a declaration).
  private func term(_ code: inout AMLCode, _ frame: AMLFrame) throws(AMLError) -> AMLValue {
    try tick()
    nesting += 1
    defer { nesting -= 1 }
    guard nesting <= AMLLimits.nesting else { throw .limit }
    let start = code.at
    let opcode = try byte(&code)
    switch opcode {
    case 0x00: return .integer(0)
    case 0x01: return .integer(1)
    case 0xff: return frame.ones
    case 0x0a: return .integer(try fixed(&code, 1))
    case 0x0b: return .integer(try fixed(&code, 2))
    case 0x0c: return .integer(try fixed(&code, 4))
    case 0x0e: return .integer(frame.mask(try fixed(&code, 8)))
    case 0x0d:
      var characters = [UInt8]()
      while true {
        let character = try byte(&code)
        if character == 0 { break }
        characters.append(character)
      }
      return .string(characters)
    case 0x11:
      let end = try package(&code)
      var inner = AMLCode(table: code.table, at: code.at, end: end)
      let size = try integer(&inner, frame)
      guard size <= UInt64(AMLLimits.objectBytes) else { throw .limit }
      var contents = Array(tables[code.table][inner.at..<end])
      if contents.count < Int(size) {
        contents += [UInt8](repeating: 0, count: Int(size) - contents.count)
      }
      code.at = end
      return .buffer(contents)
    case 0x12, 0x13:
      let end = try package(&code)
      var inner = AMLCode(table: code.table, at: code.at, end: end)
      let count = opcode == 0x12 ? Int(try byte(&inner)) : Int(clamping: try integer(&inner, frame))
      guard count <= AMLLimits.packageElements else { throw .limit }
      var elements = [AMLValue]()
      while inner.at < inner.end {
        guard elements.count < AMLLimits.packageElements else { throw .limit }
        if let lead = peek(inner), Self.startsName(lead) {
          // A name in a package is a reference to the object, not a call.
          let name = try name(&inner)
          if let path = resolve(name, frame.scope) {
            elements.append(.reference(.name(path)))
          } else {
            elements.append(.string(Array(text(name).utf8)))
          }
        } else {
          elements.append(try term(&inner, frame))
        }
      }
      while elements.count < count { elements.append(.uninitialized) }
      code.at = end
      let made = AMLValue.package(elements)
      try charge(made, depth: 0)
      return made

    case 0x06:
      let source = try name(&code)
      let alias = declared(try name(&code), frame.scope)
      guard let path = resolve(source, frame.scope) else { throw .undefined(text(source)) }
      try create(alias, .alias(path), frame)
    case 0x08:
      let path = declared(try name(&code), frame.scope)
      let value = try bounded(try term(&code, frame))
      try create(path, .value(value), frame)
    case 0x10:
      let end = try package(&code)
      let name = try name(&code)
      guard let path = resolve(name, frame.scope) else { throw .undefined(text(name)) }
      try scoped(&code, end: end, scope: path, frame)
    case 0x14:
      let end = try package(&code)
      let path = declared(try name(&code), frame.scope)
      let flags = try byte(&code)
      try create(
        path, .method(table: code.table, start: code.at, end: end, arguments: Int(flags & 7)),
        frame)
      code.at = end
    case 0x15:
      _ = try name(&code)
      _ = try fixed(&code, 2)
    case 0x5b:
      return try extended(&code, frame, start: start)

    case 0x60...0x67: return frame.locals[Int(opcode - 0x60)]
    case 0x68...0x6e: return frame.arguments[Int(opcode - 0x68)]

    case 0x70:
      let value = try term(&code, frame)
      transactionAnswer = nil
      try write(value, try place(&code, frame), frame, convert: true)
      if let answer = transactionAnswer {
        transactionAnswer = nil
        return answer
      }
      return value
    case 0x9d:
      let value = try term(&code, frame)
      try write(value, try place(&code, frame), frame, convert: false)
      return value
    case 0x71: return .reference(try place(&code, frame))
    case 0x72, 0x74, 0x77, 0x79, 0x7a, 0x7b, 0x7c, 0x7d, 0x7e, 0x7f, 0x85:
      let a = try integer(&code, frame), b = try integer(&code, frame)
      let result: UInt64
      switch opcode {
      case 0x72: result = a &+ b
      case 0x74: result = a &- b
      case 0x77: result = a &* b
      case 0x79: result = b >= 64 ? 0 : a << b
      case 0x7a: result = b >= 64 ? 0 : a >> b
      case 0x7b: result = a & b
      case 0x7c: result = ~(a & b)
      case 0x7d: result = a | b
      case 0x7e: result = ~(a | b)
      case 0x7f: result = a ^ b
      default:
        guard b != 0 else { throw .divideByZero }
        result = a % b
      }
      return try finish(.integer(frame.mask(result)), &code, frame)
    case 0x78:
      let a = try integer(&code, frame), b = try integer(&code, frame)
      guard b != 0 else { throw .divideByZero }
      try write(.integer(a % b), try place(&code, frame), frame, convert: true)
      return try finish(.integer(a / b), &code, frame)
    case 0x75, 0x76:
      let place = try place(&code, frame)
      let old = try integer(try read(place, frame), frame)
      let value = AMLValue.integer(frame.mask(opcode == 0x75 ? old &+ 1 : old &- 1))
      try write(value, place, frame, convert: true)
      return value
    case 0x80:
      return try finish(.integer(frame.mask(~(try integer(&code, frame)))), &code, frame)
    case 0x81:
      let value = try integer(&code, frame)
      return try finish(.integer(UInt64(64 - value.leadingZeroBitCount)), &code, frame)
    case 0x82:
      let value = try integer(&code, frame)
      return try finish(
        .integer(value == 0 ? 0 : UInt64(value.trailingZeroBitCount + 1)), &code, frame)
    case 0x73:
      let a = try term(&code, frame), b = try term(&code, frame)
      let joined: AMLValue
      switch a {
      case .string(let left): joined = .string(left + (try string(b, frame, decimal: false)))
      case .buffer(let left): joined = .buffer(left + (try bytes(b, frame)))
      default:
        let left = amlBytes(try integer(a, frame), count: frame.integerBytes)
        if case .integer = b {
          joined = .buffer(left + amlBytes(try integer(b, frame), count: frame.integerBytes))
        } else if case .string(let right) = b {
          joined = .string(try string(a, frame, decimal: false) + right)
        } else {
          joined = .buffer(left + (try bytes(b, frame)))
        }
      }
      return try finish(joined, &code, frame)
    case 0x84:
      // Two resource templates joined: both end tags go, one is appended.
      guard case .buffer(let a) = try term(&code, frame), case .buffer(let b) = try term(&code, frame)
      else { throw .type }
      func body(_ template: [UInt8]) -> [UInt8] {
        template.count >= 2 && template[template.count - 2] == 0x79
          ? Array(template.dropLast(2)) : template
      }
      return try finish(.buffer(body(a) + body(b) + [0x79, 0]), &code, frame)
    case 0x83:
      let value = try term(&code, frame)
      switch value {
      case .reference(let target): return try read(target, frame)
      case .string(let characters):
        guard let parsed = parseName(characters) else {
          throw .undefined(String(decoding: characters, as: UTF8.self))
        }
        guard let path = resolve(parsed, frame.scope) else { throw .undefined(text(parsed)) }
        return try readObject(path, frame)
      default: return value
      }
    case 0x86:
      let place = try place(&code, frame)
      let value = try integer(&code, frame)
      guard case .name(let path) = place else { throw .type }
      switch lookup(path)?.object {
      case .device?, .processor?, .thermalZone?:
        if notifications.count < AMLLimits.notifications {
          notifications.append(AMLNotification(path: path, value: value))
        } else {
          notificationsLost = true
        }
      default: throw .type
      }
    case 0x87:
      var value = try read(try place(&code, frame), frame)
      if case .reference(let inner) = value { value = try read(inner, frame) }
      switch value {
      case .buffer(let bytes), .string(let bytes): return .integer(UInt64(bytes.count))
      case .package(let elements): return .integer(UInt64(elements.count))
      default: throw .type
      }
    case 0x88:
      let result: AMLValue
      if let source = try simplePlace(&code, frame) {
        let index = Int(clamping: try integer(&code, frame))
        _ = try read(.index(source, index), frame)
        result = .reference(.index(source, index))
      } else {
        let container = try term(&code, frame)
        let index = Int(clamping: try integer(&code, frame))
        switch container {
        case .reference(let inner):
          _ = try read(.index(inner, index), frame)
          result = .reference(.index(inner, index))
        case .package(let elements):
          guard index < elements.count else { throw .type }
          result = elements[index]
        case .buffer(let bytes), .string(let bytes):
          guard index < bytes.count else { throw .type }
          result = .integer(UInt64(bytes[index]))
        default: throw .type
        }
      }
      try write(result, try place(&code, frame), frame, convert: true)
      return result
    case 0x89:
      guard case .package(let elements) = try term(&code, frame) else { throw .type }
      let firstOperator = try byte(&code)
      let first = try term(&code, frame)
      let secondOperator = try byte(&code)
      let second = try term(&code, frame)
      let from = Int(clamping: try integer(&code, frame))
      guard firstOperator <= 5, secondOperator <= 5 else { throw .malformed(at: start) }
      // The element is converted to the type of the value it is matched
      // against; one that cannot be converted does not match.
      func holds(_ relation: UInt8, _ element: AMLValue, _ operand: AMLValue) -> Bool {
        guard relation != 0 else { return true }
        var element = element
        if case .reference(let target) = element {
          guard let value = try? read(target, frame) else { return false }
          element = value
        }
        switch element {
        case .integer, .string, .buffer: break
        default: return false
        }
        guard let order = try? compare(operand, element, frame) else { return false }
        switch relation {
        case 1: return order == 0
        case 2: return order >= 0
        case 3: return order > 0
        case 4: return order <= 0
        default: return order < 0
        }
      }
      var index = from
      while index < elements.count {
        try tick()
        if holds(firstOperator, elements[index], first),
          holds(secondOperator, elements[index], second)
        {
          return .integer(UInt64(index))
        }
        index += 1
      }
      return frame.ones
    case 0x8a: try createBufferField(&code, frame, bits: 32, bitIndexed: false, opcode: 0x8a)
    case 0x8b: try createBufferField(&code, frame, bits: 16, bitIndexed: false, opcode: 0x8b)
    case 0x8c: try createBufferField(&code, frame, bits: 8, bitIndexed: false, opcode: 0x8c)
    case 0x8d: try createBufferField(&code, frame, bits: 1, bitIndexed: true, opcode: 0x8d)
    case 0x8f: try createBufferField(&code, frame, bits: 64, bitIndexed: false, opcode: 0x8f)
    case 0x8e: return .integer(try typeCode(try place(&code, frame), frame))
    case 0x90:
      let a = try integer(&code, frame), b = try integer(&code, frame)
      return truth(a != 0 && b != 0, frame)
    case 0x91:
      let a = try integer(&code, frame), b = try integer(&code, frame)
      return truth(a != 0 || b != 0, frame)
    case 0x92: return truth(try integer(&code, frame) == 0, frame)
    case 0x93, 0x94, 0x95:
      let a = try term(&code, frame), b = try term(&code, frame)
      let order = try compare(a, b, frame)
      return truth(opcode == 0x93 ? order == 0 : opcode == 0x94 ? order > 0 : order < 0, frame)
    case 0x96:
      let value = try term(&code, frame)
      return try finish(.buffer(try bytes(value, frame)), &code, frame)
    case 0x97, 0x98:
      let value = try term(&code, frame)
      return try finish(.string(try string(value, frame, decimal: opcode == 0x97)), &code, frame)
    case 0x99:
      let value = try term(&code, frame)
      var number: UInt64
      if case .string(let digits) = value {
        // Explicit conversion reads decimal unless the string says 0x.
        number = 0
        let text = String(decoding: digits, as: UTF8.self)
        if text.hasPrefix("0x") || text.hasPrefix("0X") {
          for digit in text.dropFirst(2) {
            guard let nibble = digit.hexDigitValue else { break }
            number = number << 4 | UInt64(nibble)
          }
        } else {
          for digit in text {
            guard let unit = digit.wholeNumberValue else { break }
            number = number &* 10 &+ UInt64(unit)
          }
        }
      } else {
        number = try integer(value, frame)
      }
      return try finish(.integer(frame.mask(number)), &code, frame)
    case 0x9c:
      guard case .buffer(let source) = try term(&code, frame) else { throw .type }
      let limit = try integer(&code, frame)
      var characters = [UInt8]()
      for character in source {
        if character == 0 || UInt64(characters.count) >= limit { break }
        characters.append(character)
      }
      return try finish(.string(characters), &code, frame)
    case 0x9e:
      let source = try term(&code, frame)
      let index = Int(clamping: try integer(&code, frame))
      let length = Int(clamping: try integer(&code, frame))
      func slice(_ bytes: [UInt8]) -> [UInt8] {
        guard index < bytes.count else { return [] }
        return Array(bytes[index..<min(bytes.count, index + min(length, bytes.count))])
      }
      switch source {
      case .string(let characters): return try finish(.string(slice(characters)), &code, frame)
      case .buffer(let bytes): return try finish(.buffer(slice(bytes)), &code, frame)
      default: throw .type
      }

    case 0xa0:
      let end = try package(&code)
      let taken = try integer(&code, frame) != 0
      if taken {
        var body = AMLCode(table: code.table, at: code.at, end: end)
        try run(&body, frame)
      }
      code.at = end
      if peek(code) == 0xa1 {
        code.at += 1
        let otherwise = try package(&code)
        if !taken, case .normal = frame.flow {
          var body = AMLCode(table: code.table, at: code.at, end: otherwise)
          try run(&body, frame)
        }
        code.at = otherwise
      }
    case 0xa1:
      code.at = try package(&code)
    case 0xa2:
      let end = try package(&code)
      let predicate = code.at
      loop: while true {
        try tick()
        var body = AMLCode(table: code.table, at: predicate, end: end)
        if try integer(&body, frame) == 0 { break }
        try run(&body, frame)
        switch frame.flow {
        case .normal: break
        case .continueLoop: frame.flow = .normal
        case .breakLoop:
          frame.flow = .normal
          break loop
        case .returned: break loop
        }
      }
      code.at = end
    case 0xa3, 0xcc: break
    case 0xa4: frame.flow = .returned(try term(&code, frame))
    case 0xa5: frame.flow = .breakLoop
    case 0x9f: frame.flow = .continueLoop

    default:
      guard Self.startsName(opcode) else { throw .malformed(at: start) }
      code.at = start
      let name = try name(&code)
      guard let path = resolve(name, frame.scope), let found = lookup(path) else {
        throw .undefined(text(name))
      }
      switch found.object {
      case .method(_, _, _, let count):
        var arguments = [AMLValue]()
        for _ in 0..<count { arguments.append(try term(&code, frame)) }
        return try invoke(
          found.path, arguments, depth: frame.depth + 1, integerBytes: frame.integerBytes)
      case .interfaceQuery:
        return try invoke(
          found.path, [try term(&code, frame)], depth: frame.depth + 1,
          integerBytes: frame.integerBytes)
      default:
        return try readObject(found.path, frame)
      }
    }
    return .uninitialized
  }

  private func extended(_ code: inout AMLCode, _ frame: AMLFrame, start: Int) throws(AMLError)
    -> AMLValue
  {
    let opcode = try byte(&code)
    switch opcode {
    case 0x01:
      let path = declared(try name(&code), frame.scope)
      let flags = try byte(&code)
      try create(path, .mutex(syncLevel: flags & 0x0f, held: 0), frame)
    case 0x02:
      try create(declared(try name(&code), frame.scope), .event(pending: 0), frame)
    case 0x12:
      let source = try target(&code, frame, missing: true)
      let destination = try place(&code, frame)
      guard let source else { return .integer(0) }
      try write(.reference(source), destination, frame, convert: false)
      return frame.ones
    case 0x13: try createBufferField(&code, frame, bits: nil, bitIndexed: true, opcode: 0x5b13)
    case 0x1f:
      // LoadTable: a table the host holds, found by its header.
      var operands: [AMLValue] = []
      for _ in 0..<6 { operands.append(try term(&code, frame)) }
      func characters(_ value: AMLValue) throws(AMLError) -> [UInt8] {
        guard case .string(let text) = value else { throw .type }
        return text
      }
      let signature = try characters(operands[0])
      let rootText = try characters(operands[3])
      let parameterText = try characters(operands[4])
      guard
        let table = host.table(
          signature: signature, oemID: try characters(operands[1]),
          oemTableID: try characters(operands[2])),
        table.count <= AMLLimits.objectBytes
      else { return .integer(0) }
      var root = "\\"
      if !rootText.isEmpty {
        guard let named = parseName(rootText), let path = resolve(named, frame.scope) else {
          throw .undefined(String(decoding: rootText, as: UTF8.self))
        }
        root = path
      }
      guard try loadNested(table, scope: root, frame) != nil else { return .integer(0) }
      if !parameterText.isEmpty {
        guard let named = parseName(parameterText), let path = resolve(named, root) else {
          throw .undefined(String(decoding: parameterText, as: UTF8.self))
        }
        try write(operands[5], .name(path), frame, convert: true)
      }
      return frame.ones
    case 0x20:
      let source = try name(&code)
      guard let path = resolve(source, frame.scope) else { throw .undefined(text(source)) }
      let block = try blockBytes(path, frame)
      let loaded = try loadNested(block, scope: "\\", frame)
      // Load stores a DdbHandle, not an integer success flag. Only failure
      // is the integer zero ACPI specifies.
      let result = loaded.map { definitionBlockHandle($0) } ?? .integer(0)
      try write(result, try place(&code, frame), frame, convert: true)
      return result
    case 0x21:
      try wait(microseconds: integer(&code, frame))
    case 0x22:
      let milliseconds = try integer(&code, frame)
      let (microseconds, overflow) = milliseconds.multipliedReportingOverflow(by: 1000)
      guard !overflow else { throw .limit }
      try wait(microseconds: microseconds)
    case 0x23:
      let path = try mutexObject(try place(&code, frame), frame)
      _ = try fixed(&code, 2)
      guard case .mutex(let level, let held) = objects[path] else { throw .type }
      // ACPI's ordering rule applies even to recursive acquisition: the
      // running thread may only acquire at or above its current sync level.
      guard currentMutexSyncLevel <= level, held < .max else { throw .mutex }
      if held == 0 {
        mutexOriginalSyncLevels[path] = currentMutexSyncLevel
        acquiredMutexes.insert(path, at: 0)
        currentMutexSyncLevel = level
      }
      objects[path] = .mutex(syncLevel: level, held: held + 1)
      return .integer(0)
    case 0x24:
      let path = try eventObject(try place(&code, frame), frame)
      guard case .event(let pending) = objects[path] else { throw .type }
      objects[path] = .event(pending: pending == .max ? pending : pending + 1)
    case 0x25:
      let path = try eventObject(try place(&code, frame), frame)
      let timeout = try integer(&code, frame)
      guard case .event(let pending) = objects[path] else { throw .type }
      if pending > 0 {
        objects[path] = .event(pending: pending - 1)
        return .integer(0)
      }
      // No other AML thread runs inside this evaluation, so an infinite wait
      // can never be woken; a finite one necessarily times out after real time.
      guard timeout < 0xffff else { throw .wouldBlock }
      let (microseconds, overflow) = timeout.multipliedReportingOverflow(by: 1000)
      guard !overflow else { throw .limit }
      // A zero timeout is a poll, not a host sleep of zero duration.
      if microseconds != 0 { try wait(microseconds: microseconds) }
      return frame.ones
    case 0x26:
      let path = try eventObject(try place(&code, frame), frame)
      guard case .event = objects[path] else { throw .type }
      objects[path] = .event(pending: 0)
    case 0x27:
      let path = try mutexObject(try place(&code, frame), frame)
      guard case .mutex(let level, let held) = objects[path] else { throw .type }
      // Releasing below the thread's current level means firmware violated
      // mutex ordering; a mutex nobody holds has nothing to release.
      guard held > 0, level == currentMutexSyncLevel else { throw .mutex }
      let previous = acquiredMutexes.first.flatMap { mutexOriginalSyncLevels[$0] } ?? 0
      let remaining = held - 1
      objects[path] = .mutex(syncLevel: level, held: remaining)
      if remaining == 0 {
        unlinkMutex(path)
        currentMutexSyncLevel = previous
      }
    case 0x28:
      // FromBCD: every consumed nibble is a decimal digit. The integer
      // conversion has already narrowed the operand to the table's width.
      var value = try integer(&code, frame)
      var result: UInt64 = 0
      var scale: UInt64 = 1
      while value != 0 {
        let digit = value & 0xf
        guard digit <= 9 else { throw .numericOverflow }
        result &+= digit &* scale
        scale &*= 10
        value >>= 4
      }
      return try finish(.integer(frame.mask(result)), &code, frame)
    case 0x29:
      // ToBCD is defined only when the decimal digits fit the table's
      // integer width: eight digits in a 32-bit table, sixteen in a 64-bit
      // one. A wider value is an error, not a truncated encoding.
      var value = try integer(&code, frame)
      var result: UInt64 = 0
      var shift: UInt64 = 0
      while value != 0 {
        guard shift < UInt64(frame.integerBytes * 8) else { throw .numericOverflow }
        result |= (value % 10) << shift
        value /= 10
        shift += 4
      }
      return try finish(.integer(frame.mask(result)), &code, frame)
    case 0x30: return .integer(2)
    case 0x31: return .uninitialized
    case 0x32:
      throw .fatal
    case 0x33:
      // Timer is the machine's monotonic 100 ns clock. The interpreter's
      // step count is not time, and inventing one would make firmware time
      // dependent on how much AML happened to run.
      guard let time = host.timer() else { throw .unsupported(opcode: 0x5b33) }
      return .integer(time)
    case 0x2a:
      let handle = try term(&code, frame)
      guard case .definitionBlock(let handle) = handle else { throw .type }
      try unloadDefinitionBlock(handle)
    case 0x80:
      let path = declared(try name(&code), frame.scope)
      let space = try byte(&code)
      let base = try integer(&code, frame)
      let length = try integer(&code, frame)
      try create(path, .region(space: space, base: base, length: length), frame)
    case 0x81:
      let end = try package(&code)
      let name = try name(&code)
      guard let region = resolve(name, frame.scope) else { throw .undefined(text(name)) }
      let flags = try byte(&code)
      try fieldList(&code, end: end, flags: flags, backing: .region(region), frame)
    case 0x86:
      let end = try package(&code)
      let selector = try name(&code)
      let data = try name(&code)
      guard let selectorPath = resolve(selector, frame.scope),
        let dataPath = resolve(data, frame.scope)
      else { throw .undefined(text(selector)) }
      let flags = try byte(&code)
      try fieldList(
        &code, end: end, flags: flags, backing: .index(index: selectorPath, data: dataPath), frame)
    case 0x87:
      let end = try package(&code)
      let regionName = try name(&code)
      let selector = try name(&code)
      guard let region = resolve(regionName, frame.scope) else {
        throw .undefined(text(regionName))
      }
      guard let selectorPath = resolve(selector, frame.scope) else {
        throw .undefined(text(selector))
      }
      let value = try integer(&code, frame)
      let flags = try byte(&code)
      try fieldList(
        &code, end: end, flags: flags,
        backing: .bank(region: region, selector: selectorPath, value: value), frame)
    case 0x88:
      let path = declared(try name(&code), frame.scope)
      var operands: [[UInt8]] = []
      for _ in 0..<3 {
        guard case .string(let text) = try term(&code, frame) else { throw .type }
        operands.append(text)
      }
      // Without the table the region exists and every access is refused.
      let table =
        host.table(signature: operands[0], oemID: operands[1], oemTableID: operands[2]) ?? []
      guard table.count <= AMLLimits.objectBytes, dataTables.count < AMLLimits.tables else {
        throw .limit
      }
      dataTables.append(table)
      try create(path, .dataRegion(dataTables.count - 1), frame)
    case 0x82, 0x85:
      let end = try package(&code)
      let path = declared(try name(&code), frame.scope)
      try create(path, opcode == 0x82 ? .device : .thermalZone, frame)
      try scoped(&code, end: end, scope: path, frame)
    case 0x83:
      let end = try package(&code)
      let path = declared(try name(&code), frame.scope)
      _ = try fixed(&code, 6)
      try create(path, .processor, frame)
      try scoped(&code, end: end, scope: path, frame)
    case 0x84:
      let end = try package(&code)
      let path = declared(try name(&code), frame.scope)
      _ = try fixed(&code, 3)
      try create(path, .powerResource, frame)
      try scoped(&code, end: end, scope: path, frame)
    default:
      throw .unsupported(opcode: 0x5b00 | UInt16(opcode))
    }
    return .uninitialized
  }
}
