/// The LZRAVEN encoder's parser: an optimal parse over at most 4096
/// positions at a time, priced with the adaptive model as it stands when
/// the parse starts (see `LZRavenPrice`, `LZRavenCostCaches`), whose
/// decisions are then handed out one token at a time.
///
/// From each reachable position the parse prices a literal; a literal then
/// a recent-distance-0 match (unless a literal is already the best way to
/// the next position); the recent distances, each adding only lengths
/// beyond those already priced (a 1-byte repeat first when distance 0
/// matches, lengths up to 17 as short and longer ones as long matches); a
/// recent-distance match then up to three literals and a recent-distance-0
/// match, when the four bytes before the position differ at that distance;
/// new-distance matches beyond the best recent length; and a new match then
/// up to two literals and a recent-distance-0 match. Matches stop at the
/// parse horizon, recent lengths at 348, follow-up matches at 63 bytes. A
/// recent or new match of at least 64 bytes ends the parse at once.
struct LZRavenOptimalParser {
    private struct Node {
        var cost = LZRavenOptimalParser.unreachable
        /// New distance, or recent-distance index.
        var distance = 0
        /// Bytes from the predecessor.
        var length = 0
        /// 0 new match, 7 short repeat, 8 / 12 short / long recent match,
        /// 16 literal, 17 compound (`first` command, `literals`, then a
        /// recent-distance-0 match of `followLength`).
        var command = 0
        var first = 0
        var literals = 0
        var followLength = 0
        var recent = SIMD4<UInt32>(repeating: 1)
        var state = 0
    }

    private static let horizon = 0x1000
    private static let unreachable = 0xffff_ffff
    private static let longestRecent = 348
    private static let longestFollow = 63

    private var finder: LZRavenMatchFinder
    private var caches = LZRavenCostCaches()
    private var nodes = [Node](repeating: Node(), count: LZRavenOptimalParser.horizon + 1024)
    private var plan: [LZRavenToken] = []
    private var planned = 0
    /// Highest node index the current parse has initialised.
    private var top = 1
    private var source: [UInt8] { finder.source }

    /// `source` is the whole (filtered) input followed by at least 16 zero
    /// bytes; `count` is the input length.
    init(source: [UInt8], count: Int) {
        finder = LZRavenMatchFinder(source: source, count: count)
    }

    /// Rebuilds the cost caches and drops any planned tokens.
    mutating func beginBlock(model: LZRavenModel) {
        caches.rebuild(model.tables)
        plan.removeAll(keepingCapacity: true)
        planned = 0
    }

    /// Updates the cost caches after `token` was coded at `position`.
    mutating func didCode(_ token: LZRavenToken, at position: Int, model: LZRavenModel) {
        switch token {
        case .recentMatch(_, let length):
            caches.didCodeRecent(model.tables, slot: position & 3, length: length)
        case .match(let length, let distance):
            caches.didCodeMatch(model.tables, distanceClass: Self.distanceClass(distance), slot: position & 3, length: length)
        case .literal, .shortRepeat:
            break
        }
    }

    /// The state after a command of the given row (0-6 new match, 7 short
    /// repeat, 8-15 recent match, 16 literal).
    private static func nextState(_ row: Int, _ state: Int) -> Int {
        switch row {
        case ...6: state < 9 ? 11 : 13
        case 7: state < 9 ? 9 : 12
        case 16: LZRavenBlockEncoder.nextStateAfterLiteral[state]
        default: state < 9 ? 10 : 12
        }
    }

    /// The command row of a recent-distance match of `length`.
    private static func recentRow(_ length: Int) -> Int {
        length < 2 ? 7 : length < 18 ? 8 : 12
    }

    static func distanceClass(_ distance: Int) -> Int {
        let bits = Int.bitWidth - ((distance - 1) | 16).leadingZeroBitCount
        return max((bits - 5) >> 2, 0)
    }

    private static func distancePrice(_ tables: [UInt16], _ distance: Int) -> Int {
        let value = distance - 1
        var distanceClass = 0, high = value >> 4, extra = 0
        if value > 255 {
            let bits = Int.bitWidth - value.leadingZeroBitCount
            let code = (((value >> (bits - 3)) & 3) | ((bits - 1) << 2)) + 0xf0
            extra = ((bits - 1) << 10) - 6144
            distanceClass = (code >> 4) & 15
            high = code & 15
        }
        let base = LZRavenModel.Table.distance + distanceClass * 32
        return extra + LZRavenPrice.symbol(tables, base, high) + LZRavenPrice.symbol(tables, base + 16, value & 15)
    }

    /// Price of the literal at `position` in `state` with recent distance 0
    /// at `recent`, its flag included.
    private func literalPrice(_ tables: [UInt16], _ state: Int, _ position: Int, _ recent: Int) -> Int {
        typealias Table = LZRavenModel.Table
        let slot = position & 3
        let byte = Int(source[position])
        let context = slot * 4 + Int(source[position - 1]) >> 6
        var price = LZRavenPrice.one(tables, Table.binary + state * 4 + slot)
        let high: Int, low: Int
        if state <= 2 {
            high = Table.literalHigh + context * 16
            low = Table.literalLow + (context * 16 + byte >> 4) * 16
        } else {
            let matched = Int(source[position - recent])
            let lam = LZRavenBlockEncoder.lamContext[state]
            high = Table.matchedLiteralHigh + ((lam * 4 + Int(source[position - 1]) >> 6) * 16 + matched >> 4) * 16
            low = (matched ^ byte) <= 15
                ? Table.matchedLiteralLow + (lam * 16 + matched & 15) * 16
                : Table.literalLow + (context * 16 + byte >> 4) * 16
        }
        price += LZRavenPrice.symbol(tables, high, byte >> 4) + LZRavenPrice.symbol(tables, low, byte & 15)
        return price
    }

    /// Price of a recent-distance-0 match of `length` at `position` in `state`.
    private func followPrice(_ tables: [UInt16], _ state: Int, _ position: Int, _ length: Int) -> Int {
        typealias Table = LZRavenModel.Table
        let slot = position & 3
        return LZRavenPrice.zero(tables, Table.binary + state * 4 + slot)
            + LZRavenPrice.symbol(tables, Table.command + state * 16, Self.recentRow(length))
            + caches.recent(slot, length)
    }

    private func word(at position: Int) -> UInt32 {
        source.withUnsafeBytes { UInt32(littleEndian: $0.loadUnaligned(fromByteOffset: position, as: UInt32.self)) }
    }

    /// The next token at `position` for a block whose tokens end at `end`.
    mutating func nextToken(model: LZRavenModel, position: Int, end: Int) -> LZRavenToken {
        if planned < plan.count {
            defer { planned += 1 }
            return plan[planned]
        }
        typealias Table = LZRavenModel.Table
        let tables = model.tables
        let horizonEnd = min(end, position + Self.horizon)
        nodes[0] = Node(
            cost: 0, recent: SIMD4(model.recentDistances.map { UInt32($0) }), state: model.state)
        nodes[1].cost = Self.unreachable
        nodes[1].command = 18
        top = 1
        var recentLengths = [0, 0, 0, 0]
        var index = 0
        while true {
            let current = position + index
            if index > 0 {
                var node = nodes[index]
                let predecessor = nodes[index - node.length]
                let first: Int
                if node.command <= 16 {
                    node.state = Self.nextState(node.command, predecessor.state)
                    first = node.command
                } else {
                    node.state = Self.nextState(Self.recentRow(node.followLength), 0)
                    first = node.first
                }
                node.recent = predecessor.recent
                if first <= 6 {
                    node.recent = SIMD4(UInt32(node.distance), node.recent[0], node.recent[1], node.recent[2])
                } else if first != 7 && first != 16 {
                    let chosen = node.recent[node.distance]
                    for slot in stride(from: node.distance, to: 0, by: -1) { node.recent[slot] = node.recent[slot - 1] }
                    node.recent[0] = chosen
                }
                nodes[index] = node
            }
            let node = nodes[index]
            let remaining = horizonEnd - current
            let recentCap = min(remaining, Self.longestRecent)
            var best = 0
            for slot in 0..<4 {
                var length = finder.extend(current - Int(node.recent[slot]), current, from: 0, cap: recentCap)
                if slot > 0 && length == 1 { length = 0 }
                if length > recentLengths[best] { best = slot }
                recentLengths[slot] = length
            }
            let bestRecent = recentLengths[best]
            if bestRecent >= LZRavenMatchFinder.niceLength {
                return finish(at: index, command: Self.recentRow(bestRecent), length: bestRecent, distance: best)
            }
            let longest = min(finder.search(current), remaining)
            if longest >= LZRavenMatchFinder.niceLength, let match = finder.matches.last {
                return finish(at: index, command: 0, length: longest, distance: match.distance)
            }
            if index + bestRecent + longest == 0 { return .literal }
            reach(index + max(bestRecent, 1))
            let slot = current & 3
            let state = node.state
            let recent0 = Int(node.recent[0])
            let literal = literalPrice(tables, state, current, recent0)
            if literal + node.cost < nodes[index + 1].cost {
                nodes[index + 1].cost = literal + node.cost
                nodes[index + 1].distance = 0
                nodes[index + 1].length = 1
                nodes[index + 1].command = 16
            }

            // A literal, then a recent-distance-0 match.
            var startLength = 2
            if recentLengths[0] != 0 {
                startLength = 1
            } else if nodes[index + 1].command != 16 {
                let next = current + 1
                let left = horizonEnd - next
                if left != 0 && source[next] == source[next - recent0] {
                    let length = finder.extend(next - recent0, next, from: 1, cap: min(Self.longestFollow, left))
                    let price = literal + followPrice(tables, Self.nextState(16, state), next, length) + node.cost
                    reach(index + length + 1)
                    let target = index + length + 1
                    if price < nodes[target].cost {
                        nodes[target].cost = price
                        nodes[target].distance = 0
                        nodes[target].length = length + 1
                        nodes[target].command = 17
                        nodes[target].first = 16
                        nodes[target].literals = 0
                        nodes[target].followLength = length
                    }
                }
            }

            // Recent distances.
            let flag = LZRavenPrice.zero(tables, Table.binary + state * 4 + slot)
            let commands = Table.command + state * 16
            for recentIndex in 0..<4 {
                let topLength = recentLengths[recentIndex]
                guard startLength <= topLength else { continue }
                let distance = Int(node.recent[recentIndex])
                var price = 0
                var row = 7
                if startLength == 1 {
                    price = flag + LZRavenPrice.symbol(tables, commands, 7)
                    if price + node.cost < nodes[index + 1].cost {
                        nodes[index + 1].cost = price + node.cost
                        nodes[index + 1].distance = recentIndex
                        nodes[index + 1].length = 1
                        nodes[index + 1].command = 7
                    }
                    startLength = 2
                }
                let shortEnd = min(topLength, 17)
                if startLength <= shortEnd {
                    let base = flag + LZRavenPrice.symbol(tables, commands, 8 + recentIndex)
                    for length in startLength...shortEnd {
                        price = base + caches.recent(slot, length)
                        if price + node.cost < nodes[index + length].cost {
                            nodes[index + length].cost = price + node.cost
                            nodes[index + length].distance = recentIndex
                            nodes[index + length].length = length
                            nodes[index + length].command = 8
                        }
                    }
                    startLength = shortEnd + 1
                    row = 8
                }
                if startLength <= topLength {
                    let base = flag + LZRavenPrice.symbol(tables, commands, 12 + recentIndex)
                    for length in startLength...topLength {
                        price = base + caches.recent(slot, length)
                        if price + node.cost < nodes[index + length].cost {
                            nodes[index + length].cost = price + node.cost
                            nodes[index + length].distance = recentIndex
                            nodes[index + length].length = length
                            nodes[index + length].command = 12
                        }
                    }
                    startLength = topLength + 1
                    row = 12
                }
                guard current >= distance + 4, word(at: current - 4) != word(at: current - 4 - distance),
                      current + topLength < horizonEnd
                else { continue }
                considerFollow(
                    tables, from: index, at: current, node: node, row: row, length: topLength, distance: distance,
                    recorded: recentIndex, price: price, maximumLiterals: 3, horizonEnd: horizonEnd)
            }

            // New distances.
            if longest > 1 {
                reach(index + longest)
                var startLength = max(bestRecent + 1, 2)
                for match in finder.matches {
                    let topLength = min(match.length, longest)
                    guard startLength <= topLength else { continue }
                    let distanceClass = Self.distanceClass(match.distance)
                    let base = flag + LZRavenPrice.symbol(tables, commands, distanceClass)
                        + Self.distancePrice(tables, match.distance)
                    var price = 0
                    for length in startLength...topLength {
                        price = base + caches.match(distanceClass, slot, length)
                        if price + node.cost < nodes[index + length].cost {
                            nodes[index + length].cost = price + node.cost
                            nodes[index + length].distance = match.distance
                            nodes[index + length].length = length
                            nodes[index + length].command = 0
                        }
                    }
                    startLength = topLength + 1
                    guard current + topLength < horizonEnd else { continue }
                    considerFollow(
                        tables, from: index, at: current, node: node, row: 0, length: topLength, distance: match.distance,
                        recorded: match.distance, price: price, maximumLiterals: 2, horizonEnd: horizonEnd)
                }
            }
            index += 1
            if index >= top {
                return finish(at: nil, command: 0, length: 0, distance: 0)
            }
        }
    }

    /// Marks nodes up to `index` unreached the first time the parse gets there.
    private mutating func reach(_ index: Int) {
        guard top < index else { return }
        for node in (top + 1)...index { nodes[node].cost = Self.unreachable }
        top = index
    }

    /// Prices a command of `row` and `length` at `distance` from node
    /// `index` (costing `price` on its own), followed by literals and a
    /// match at the same distance. The literals run until the first byte
    /// that matches at the distance; there must be at least one and at most
    /// `maximumLiterals`, all before the horizon.
    private mutating func considerFollow(
        _ tables: [UInt16], from index: Int, at current: Int, node: Node, row: Int, length: Int, distance: Int,
        recorded: Int, price: Int, maximumLiterals: Int, horizonEnd: Int
    ) {
        let after = current + length
        var literals = 0
        while source[after + literals] != source[after + literals - distance] {
            guard after + literals + 1 < horizonEnd, literals < maximumLiterals else { return }
            literals += 1
        }
        guard literals > 0 else { return }
        let next = after + literals
        let follow = finder.extend(next - distance, next, from: 1, cap: min(Self.longestFollow, horizonEnd - next))
        var state = Self.nextState(row, node.state)
        var total = price
        for literal in 0..<literals {
            total += literalPrice(tables, state, after + literal, distance)
            state = Self.nextState(16, state)
        }
        total += followPrice(tables, state, next, follow) + node.cost
        let span = length + literals + follow
        reach(index + span)
        guard total < nodes[index + span].cost else { return }
        nodes[index + span].cost = total
        nodes[index + span].distance = recorded
        nodes[index + span].length = span
        nodes[index + span].command = 17
        nodes[index + span].first = row
        nodes[index + span].literals = literals
        nodes[index + span].followLength = follow
    }

    /// Rebuilds the cheapest path to node `last` (or, for an immediate
    /// decision at `index`, to that decision), plans its tokens and returns
    /// the first.
    private mutating func finish(at index: Int?, command: Int, length: Int, distance: Int) -> LZRavenToken {
        var last = top
        if let index {
            if index == 0 { return Self.token(command: command, length: length, distance: distance) }
            last = index + length
            nodes[last].cost = 0
            nodes[last].distance = distance
            nodes[last].length = length
            nodes[last].command = command
        }
        var path: [Int] = []
        var node = last
        while node > 0 {
            path.append(node)
            node -= nodes[node].length
        }
        plan.removeAll(keepingCapacity: true)
        for step in path.reversed() {
            let node = nodes[step]
            if node.command == 17 {
                let firstLength = node.length - node.literals - node.followLength
                plan.append(Self.token(command: node.first, length: firstLength, distance: node.distance))
                for _ in 0..<node.literals { plan.append(.literal) }
                plan.append(Self.token(command: Self.recentRow(node.followLength), length: node.followLength, distance: 0))
            } else {
                plan.append(Self.token(command: node.command, length: node.length, distance: node.distance))
            }
        }
        planned = 1
        return plan[0]
    }

    private static func token(command: Int, length: Int, distance: Int) -> LZRavenToken {
        switch command {
        case 16: .literal
        case 7: .shortRepeat
        case 8, 12: .recentMatch(index: distance, length: length)
        default: .match(length: length, distance: distance)
        }
    }
}
