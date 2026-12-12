/// Fixed endpoint-filter attachment storage of one worker (decision
/// NET-170). A live attachment occupies one inline record; exact hook-token
/// lookup probes owner memory, and each endpoint's evaluation chain is an
/// intrusive list bounded by the chain limit. Neither attachment population
/// nor chain memory grows behind kernel composition. The handler value is
/// the probe dispatcher's composition-owned closure: the table owns only
/// the fixed reference storage that reaches it.
///
/// Copies of this value name the same storage. Every operation is
/// serialized by the worker that owns the table.
struct EndpointFilterAttachment {
  let token: UInt64
  let handler: (EndpointFilterContext) -> EndpointFilterVerdict
}

struct EndpointFilterAttachmentTable {
  typealias Attachment = EndpointFilterAttachment

  private let objects: UnsafeMutableRawBufferPointer
  private let words: UnsafeMutableBufferPointer<UInt64>
  private let tokens: WordMap
  private let endpoints: WordMap

  private static let header = 4

  private static var objectStride: Int {
    let stride = MemoryLayout<Attachment>.stride
    let alignment = MemoryLayout<Attachment>.alignment
    return (stride + alignment - 1) / alignment * alignment
  }

  static func objectBytes(attachments: Int) -> Int? {
    guard attachments > 0, attachments <= WordMap.capacityLimit,
      attachments <= Int.max / objectStride
    else { return nil }
    return attachments * objectStride
  }

  private static func tokenWords(attachments: Int) -> Int? {
    WordMap.storageWords(capacity: attachments, valueWords: 2)
  }

  private static func endpointWords(endpoints: Int) -> Int? {
    WordMap.storageWords(capacity: endpoints, valueWords: 3)
  }

  static func storageWords(attachments: Int, endpoints: Int) -> Int? {
    guard attachments > 0, attachments <= WordMap.capacityLimit,
      endpoints > 0, endpoints <= WordMap.capacityLimit,
      let tokenWords = tokenWords(attachments: attachments),
      let endpointWords = endpointWords(endpoints: endpoints),
      attachments <= (Int.max - header) / 3
    else { return nil }
    let fixed = header + attachments * 3
    guard tokenWords <= Int.max - fixed, endpointWords <= Int.max - fixed - tokenWords
    else { return nil }
    return fixed + tokenWords + endpointWords
  }

  private static func freeIndex(_ index: Int) -> Int { header + index }
  private static func ownerIndex(attachments: Int, slot: Int) -> Int { header + attachments + slot }
  private static func nextIndex(attachments: Int, slot: Int) -> Int {
    header + attachments * 2 + slot
  }
  private static func tokenStorageOffset(attachments: Int) -> Int { header + attachments * 3 }

  private static func tokenStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, attachments: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let count = tokenWords(attachments: attachments), let base = words.baseAddress,
      words.count >= tokenStorageOffset(attachments: attachments) + count
    else { return nil }
    return UnsafeMutableBufferPointer(
      start: base.advanced(by: tokenStorageOffset(attachments: attachments)), count: count)
  }

  private static func endpointStorageOffset(attachments: Int) -> Int? {
    guard let tokenWords = tokenWords(attachments: attachments) else { return nil }
    return tokenStorageOffset(attachments: attachments) + tokenWords
  }

  private static func endpointStorage(
    _ words: UnsafeMutableBufferPointer<UInt64>, attachments: Int, endpoints: Int
  ) -> UnsafeMutableBufferPointer<UInt64>? {
    guard let offset = endpointStorageOffset(attachments: attachments),
      let count = endpointWords(endpoints: endpoints), let base = words.baseAddress,
      words.count >= offset + count
    else { return nil }
    return UnsafeMutableBufferPointer(start: base.advanced(by: offset), count: count)
  }

  /// Format fixed storage for `attachments` attachments distributed over
  /// at most `endpoints` endpoints. Nil when a measure is out of range or
  /// either allocation is short.
  init?(
    formatting objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>, attachments: Int, endpoints: Int
  ) {
    guard let objectBytes = Self.objectBytes(attachments: attachments),
      let wordCount = Self.storageWords(attachments: attachments, endpoints: endpoints),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<Attachment>.alignment) == 0,
      let tokenStorage = Self.tokenStorage(words, attachments: attachments),
      let endpointStorage = Self.endpointStorage(
        words, attachments: attachments, endpoints: endpoints),
      let tokens = WordMap(formatting: tokenStorage, capacity: attachments, valueWords: 2),
      let endpointsMap = WordMap(formatting: endpointStorage, capacity: endpoints, valueWords: 3)
    else { return nil }
    self.objects = objects
    self.words = words
    self.tokens = tokens
    self.endpoints = endpointsMap
    words[0] = UInt64(attachments)
    words[1] = UInt64(endpoints)
    words[2] = UInt64(attachments)
    words[3] = 0
    for index in 0..<attachments {
      words[Self.freeIndex(index)] = UInt64(attachments - index)
      words[Self.ownerIndex(attachments: attachments, slot: index)] = 0
      words[Self.nextIndex(attachments: attachments, slot: index)] = 0
    }
  }

  /// Attach storage already formatted as a table. Nil when its header or
  /// indexes do not describe storage of the supplied size.
  init?(
    attaching objects: UnsafeMutableRawBufferPointer,
    words: UnsafeMutableBufferPointer<UInt64>
  ) {
    guard words.count >= Self.header, words[0] >= 1, words[0] <= UInt64(WordMap.capacityLimit),
      words[1] >= 1, words[1] <= UInt64(WordMap.capacityLimit), words[2] <= words[0]
    else { return nil }
    let attachments = Int(words[0])
    let endpointCapacity = Int(words[1])
    guard let objectBytes = Self.objectBytes(attachments: attachments),
      let wordCount = Self.storageWords(attachments: attachments, endpoints: endpointCapacity),
      objects.count >= objectBytes, words.count >= wordCount,
      let objectBase = objects.baseAddress,
      UInt(UInt(bitPattern: objectBase)) % UInt(MemoryLayout<Attachment>.alignment) == 0,
      let tokenStorage = Self.tokenStorage(words, attachments: attachments),
      let endpointStorage = Self.endpointStorage(
        words, attachments: attachments, endpoints: endpointCapacity),
      let tokens = WordMap(attaching: tokenStorage),
      let endpointsMap = WordMap(attaching: endpointStorage),
      tokens.capacity == attachments, tokens.valueWords == 2,
      endpointsMap.capacity == endpointCapacity, endpointsMap.valueWords == 3
    else { return nil }
    self.objects = objects
    self.words = words
    self.tokens = tokens
    self.endpoints = endpointsMap
  }

  var attachmentCapacity: Int { Int(words[0]) }
  var endpointCapacity: Int { Int(words[1]) }
  var count: Int { tokens.count }
  var isEmpty: Bool { tokens.count == 0 }
  private var freeCount: Int { Int(words[2]) }

  private func object(_ slot: Int) -> UnsafeMutablePointer<Attachment> {
    precondition(slot >= 0 && slot < attachmentCapacity)
    return objects.baseAddress.unsafelyUnwrapped.advanced(by: slot * Self.objectStride)
      .assumingMemoryBound(to: Attachment.self)
  }

  private func popFreeSlot() -> Int? {
    guard freeCount > 0 else { return nil }
    words[2] -= 1
    return Int(words[Self.freeIndex(freeCount)]) - 1
  }

  private func pushFreeSlot(_ slot: Int) {
    precondition(slot >= 0 && slot < attachmentCapacity && freeCount < attachmentCapacity)
    words[Self.freeIndex(freeCount)] = UInt64(slot + 1)
    words[2] += 1
  }

  private func slot(ofToken token: UInt64) -> Int? {
    guard let position = tokens.position(of: token) else { return nil }
    let held = tokens[position, 0]
    guard held > 0 else { return nil }
    return Int(held - 1)
  }

  func contains(token: UInt64) -> Bool { slot(ofToken: token) != nil }

  func endpoint(ofToken token: UInt64) -> UInt64? {
    guard let position = tokens.position(of: token) else { return nil }
    return tokens[position, 1]
  }

  func count(for endpoint: UInt64) -> Int {
    guard let position = endpoints.position(of: endpoint) else { return 0 }
    return Int(endpoints[position, 2])
  }

  private func owner(ofSlot slot: Int) -> UInt64 {
    words[Self.ownerIndex(attachments: attachmentCapacity, slot: slot)]
  }

  private func next(ofSlot slot: Int) -> Int {
    Int(words[Self.nextIndex(attachments: attachmentCapacity, slot: slot)])
  }

  private func setNext(ofSlot slot: Int, to next: Int) {
    words[Self.nextIndex(attachments: attachmentCapacity, slot: slot)] = UInt64(next)
  }

  /// Append one attachment to `endpoint`'s chain. False, changing nothing,
  /// for a zero or duplicate token, a full table or endpoint index, or a
  /// chain already at `chainLimit`.
  @discardableResult
  func insert(
    token: UInt64, endpoint: UInt64, chainLimit: Int,
    handler: @escaping (EndpointFilterContext) -> EndpointFilterVerdict
  ) -> Bool {
    guard token != 0, endpoint != 0, chainLimit > 0, slot(ofToken: token) == nil
    else { return false }
    var endpointPosition = endpoints.position(of: endpoint)
    if let position = endpointPosition, endpoints[position, 2] >= UInt64(chainLimit) {
      return false
    }
    guard let slot = popFreeSlot() else { return false }
    guard let tokenPosition = tokens.insert(token) else {
      pushFreeSlot(slot)
      return false
    }
    if endpointPosition == nil {
      endpointPosition = endpoints.insert(endpoint)
      guard endpointPosition != nil else {
        _ = tokens.remove(token)
        pushFreeSlot(slot)
        return false
      }
    }
    guard let endpointPosition else { preconditionFailure() }
    let storedSlot = UInt64(slot + 1)
    if endpoints[endpointPosition, 2] == 0 {
      endpoints[endpointPosition, 0] = storedSlot
    } else {
      let tail = Int(endpoints[endpointPosition, 1]) - 1
      setNext(ofSlot: tail, to: slot + 1)
    }
    endpoints[endpointPosition, 1] = storedSlot
    endpoints[endpointPosition, 2] += 1
    tokens[tokenPosition, 0] = storedSlot
    tokens[tokenPosition, 1] = endpoint
    words[Self.ownerIndex(attachments: attachmentCapacity, slot: slot)] = token
    setNext(ofSlot: slot, to: 0)
    object(slot).initialize(to: Attachment(token: token, handler: handler))
    return true
  }

  /// Detach `token`, moving its handler record out. Nil means no live
  /// attachment has that token.
  func remove(token: UInt64) -> Attachment? {
    guard let tokenPosition = tokens.position(of: token) else { return nil }
    let slot = Int(tokens[tokenPosition, 0]) - 1
    let endpoint = tokens[tokenPosition, 1]
    guard slot >= 0, let endpointPosition = endpoints.position(of: endpoint)
    else { return nil }

    var previous = 0
    var at = Int(endpoints[endpointPosition, 0])
    while at != 0 && at != slot + 1 {
      previous = at
      at = next(ofSlot: at - 1)
    }
    guard at == slot + 1 else { return nil }
    let following = next(ofSlot: slot)
    if previous == 0 {
      endpoints[endpointPosition, 0] = UInt64(following)
    } else {
      setNext(ofSlot: previous - 1, to: following)
    }
    if endpoints[endpointPosition, 1] == UInt64(slot + 1) {
      endpoints[endpointPosition, 1] = UInt64(previous)
    }
    endpoints[endpointPosition, 2] -= 1
    if endpoints[endpointPosition, 2] == 0 { _ = endpoints.remove(endpoint) }
    guard tokens.remove(token) else { preconditionFailure() }
    words[Self.ownerIndex(attachments: attachmentCapacity, slot: slot)] = 0
    setNext(ofSlot: slot, to: 0)
    pushFreeSlot(slot)
    return object(slot).move()
  }

  /// Detach every filter of one endpoint and return how many there were.
  @discardableResult
  func removeAll(forEndpoint endpoint: UInt64) -> Int {
    var removed = 0
    while let position = endpoints.position(of: endpoint), endpoints[position, 0] != 0 {
      let slot = Int(endpoints[position, 0]) - 1
      let token = owner(ofSlot: slot)
      guard token != 0, remove(token: token) != nil else { break }
      removed += 1
    }
    return removed
  }

  /// Visit `endpoint`'s chain in attachment order. False from `body`
  /// ends the walk exactly where it is.
  func forEach(endpoint: UInt64, _ body: (borrowing Attachment) -> Bool) {
    guard let position = endpoints.position(of: endpoint) else { return }
    var at = Int(endpoints[position, 0])
    while at != 0 {
      let slot = at - 1
      if !body(object(slot).pointee) { return }
      at = next(ofSlot: slot)
    }
  }

  /// Move every attachment record out, leaving the table empty. Owners use
  /// this before releasing the object storage so closure captures end
  /// exactly once.
  func removeAll() {
    for slot in 0..<attachmentCapacity {
      let token = owner(ofSlot: slot)
      if token != 0 { _ = remove(token: token) }
    }
  }
}
