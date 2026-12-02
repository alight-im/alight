/// The LZMA symbol encoder and optimal parser used by `LZMA2Encoder`.
///
/// Prices are in 1/16 bit from a 128-entry table indexed by probability
/// >> 4. Distance and align price tables are refilled at the start of a
/// parse (when no symbols are pending) once 128 new-distance matches,
/// respectively 16 matches with distance slots 14 and up, were coded; a
/// length price table is refilled every 63 lengths coded with its position
/// state, from the probabilities as they were before that length (the
/// range coder applies a symbol's probability updates after it).
///
/// The parse prices up to 4096 positions ahead: literals, short repeats,
/// the four recent distances, new matches from the finder, and the
/// combinations literal + rep0, rep + literal + rep0 and match + literal +
/// rep0; a recent or new match of at least 64 bytes is taken at once.
struct LZMAEncoder {
    static let optimumSize = 1 << 12
    private static let infinity = 1 << 30
    private static let prices: [Int] = {
        var table = [Int](repeating: 0, count: 128)
        for index in stride(from: 8, to: 2048, by: 16) {
            var w = index
            var bits = 0
            for _ in 0..<4 {
                w *= w
                bits <<= 1
                while w >= 1 << 16 {
                    w >>= 1
                    bits += 1
                }
            }
            table[index >> 4] = (11 << 4) - 15 - bits
        }
        return table
    }()

    static func price0(_ probability: UInt16) -> Int { prices[Int(probability) >> 4] }
    static func price1(_ probability: UInt16) -> Int { prices[(Int(probability) ^ 2047) >> 4] }
    static func price(_ probability: UInt16, _ bit: Int) -> Int { bit == 0 ? price0(probability) : price1(probability) }

    static func treePrice(_ probabilities: [UInt16], _ base: Int, _ count: Int, _ symbol: Int) -> Int {
        var total = 0
        var node = symbol + (1 << count)
        while node != 1 {
            let bit = node & 1
            node >>= 1
            total += price(probabilities[base + node], bit)
        }
        return total
    }

    static func reverseTreePrice(_ probabilities: [UInt16], _ base: Int, _ count: Int, _ symbol: Int) -> Int {
        var total = 0
        var model = 1
        var symbol = symbol
        for _ in 0..<count {
            let bit = symbol & 1
            symbol >>= 1
            total += price(probabilities[base + model], bit)
            model = model << 1 + bit
        }
        return total
    }

    static func distanceSlot(_ distance: Int) -> Int {
        guard distance >= 4 else { return distance }
        let top = Int.bitWidth - 1 - distance.leadingZeroBitCount
        return 2 * top + ((distance >> (top - 1)) & 1)
    }

    static func afterLiteral(_ state: Int) -> Int { state < 4 ? 0 : state < 10 ? state - 3 : state - 6 }
    static func afterMatch(_ state: Int) -> Int { state < 7 ? 7 : 10 }
    static func afterRep(_ state: Int) -> Int { state < 7 ? 8 : 11 }
    static func afterShortRep(_ state: Int) -> Int { state < 7 ? 9 : 11 }

    /// Length coder: choice bits, then 3-bit low / mid trees per position
    /// state or an 8-bit high tree; prices for lengths 2 through 64.
    struct LengthEncoder {
        var choice: [UInt16] = [1024, 1024]
        var low = [UInt16](repeating: 1024, count: 4 * 8)
        var mid = [UInt16](repeating: 1024, count: 4 * 8)
        var high = [UInt16](repeating: 1024, count: 256)
        private(set) var prices = [[Int]](repeating: [Int](repeating: 0, count: 63), count: 4)
        private var counters = [0, 0, 0, 0]

        init() {
            for state in 0..<4 { refresh(state) }
        }

        mutating func refresh(_ state: Int) {
            counters[state] = 63
            let a0 = LZMAEncoder.price0(choice[0]), a1 = LZMAEncoder.price1(choice[0])
            let b0 = a1 + LZMAEncoder.price0(choice[1]), b1 = a1 + LZMAEncoder.price1(choice[1])
            for index in 0..<63 {
                prices[state][index] = index < 8
                    ? a0 + LZMAEncoder.treePrice(low, state * 8, 3, index)
                    : index < 16
                        ? b0 + LZMAEncoder.treePrice(mid, state * 8, 3, index - 8)
                        : b1 + LZMAEncoder.treePrice(high, 0, 8, index - 16)
            }
        }

        func price(_ length: Int, _ state: Int) -> Int { prices[state][length - 2] }

        mutating func encode(_ coder: inout LZMARangeEncoder, _ state: Int, _ length: Int) {
            counters[state] -= 1
            if counters[state] == 0 { refresh(state) }
            let value = length - 2
            if value < 8 {
                coder.bit(&choice, 0, 0)
                coder.tree(&low, state * 8, 3, value)
            } else {
                coder.bit(&choice, 0, 1)
                if value < 16 {
                    coder.bit(&choice, 1, 0)
                    coder.tree(&mid, state * 8, 3, value - 8)
                } else {
                    coder.bit(&choice, 1, 1)
                    coder.tree(&high, 0, 8, value - 16)
                }
            }
        }
    }

    private struct Node {
        var state = 0
        var previousIsLiteral = false
        var previousTwo = false
        var positionBeforeTwo = 0
        var backBeforeTwo = 0
        var price = 0
        var previous = 0
        /// Recent-distance index (0-3), new distance + 4, or nil for a literal.
        var back: Int? = nil
        var reps = [0, 0, 0, 0]
    }

    var finder: LZMAMatchFinder
    private let data: [UInt8]
    private var nodes = [Node](repeating: Node(), count: optimumSize)
    private var plannedEnd = 0
    private var plannedCurrent = 0
    private var longest = 0
    private var matches: [(length: Int, distance: Int)] = []

    private var isMatch = [UInt16]()
    private var isRep = [UInt16]()
    private var isRep0 = [UInt16]()
    private var isRep1 = [UInt16]()
    private var isRep2 = [UInt16]()
    private var isRep0Long = [UInt16]()
    private var literal = [UInt16]()
    private var slot = [UInt16]()
    private var special = [UInt16]()
    private var align = [UInt16]()
    private var matchLengths = LengthEncoder()
    private var repLengths = LengthEncoder()
    private var state = 0
    private var reps = [0, 0, 0, 0]
    private var matchPriceCount = 0
    private var alignPriceCount = 0
    private var slotPrices = [[Int]](repeating: [Int](repeating: 0, count: 64), count: 4)
    private var distancePrices = [[Int]](repeating: [Int](repeating: 0, count: 128), count: 4)
    private var alignPrices = [Int](repeating: 0, count: 16)

    init(data: [UInt8], count: Int) {
        self.data = data
        finder = LZMAMatchFinder(data: data, count: count)
        reset()
    }

    mutating func reset() {
        isMatch = [UInt16](repeating: 1024, count: 12 * 16)
        isRep = [UInt16](repeating: 1024, count: 12)
        isRep0 = isRep
        isRep1 = isRep
        isRep2 = isRep
        isRep0Long = [UInt16](repeating: 1024, count: 12 * 16)
        literal = [UInt16](repeating: 1024, count: 0x300 * 8)
        slot = [UInt16](repeating: 1024, count: 4 * 64)
        special = [UInt16](repeating: 1024, count: 115)
        align = [UInt16](repeating: 1024, count: 16)
        matchLengths = LengthEncoder()
        repLengths = LengthEncoder()
        state = 0
        reps = [0, 0, 0, 0]
        matchPriceCount = 1 << 31
        alignPriceCount = 1 << 31
        plannedEnd = 0
        plannedCurrent = 0
    }

    // MARK: Prices

    private func literalPrice(_ previous: UInt8, matchMode: Bool, _ matchByte: UInt8, _ byte: UInt8) -> Int {
        let base = Int(previous >> 5) * 0x300
        guard matchMode else { return Self.treePrice(literal, base, 8, Int(byte)) }
        var total = 0
        var offset = 0x100
        var symbol = Int(byte) + 0x100
        var match = Int(matchByte)
        while symbol < 0x10000 {
            match <<= 1
            let index = offset + (match & offset) + (symbol >> 8)
            total += Self.price(literal[base + index], (symbol >> 7) & 1)
            symbol <<= 1
            offset &= ~(match ^ symbol)
        }
        return total
    }

    private func shortRepPrice(_ state: Int, _ positionState: Int) -> Int {
        Self.price0(isRep0[state]) + Self.price0(isRep0Long[state * 16 + positionState])
    }

    private func pureRepPrice(_ index: Int, _ state: Int, _ positionState: Int) -> Int {
        if index == 0 { return Self.price0(isRep0[state]) + Self.price1(isRep0Long[state * 16 + positionState]) }
        let total = Self.price1(isRep0[state])
        if index == 1 { return total + Self.price0(isRep1[state]) }
        return total + Self.price1(isRep1[state]) + Self.price(isRep2[state], index - 2)
    }

    private func repPrice(_ index: Int, _ length: Int, _ state: Int, _ positionState: Int) -> Int {
        pureRepPrice(index, state, positionState) + repLengths.price(length, positionState)
    }

    private func distanceLengthPrice(_ distance: Int, _ length: Int, _ positionState: Int) -> Int {
        let distanceState = length < 6 ? length - 2 : 3
        let total = distance < 128
            ? distancePrices[distanceState][distance]
            : slotPrices[distanceState][Self.distanceSlot(distance)] + alignPrices[distance & 15]
        return total + matchLengths.price(length, positionState)
    }

    private mutating func fillDistancePrices() {
        for distanceState in 0..<4 {
            for code in 0..<46 { slotPrices[distanceState][code] = Self.treePrice(slot, distanceState * 64, 6, code) }
            for code in 14..<46 { slotPrices[distanceState][code] += (((code >> 1) - 1) - 4) << 4 }
            for distance in 0..<4 { distancePrices[distanceState][distance] = slotPrices[distanceState][distance] }
        }
        for distance in 4..<128 {
            let code = Self.distanceSlot(distance)
            let footer = (code >> 1) - 1
            let base = (2 | (code & 1)) << footer
            let total = Self.reverseTreePrice(special, base - code - 1, footer, distance - base)
            for distanceState in 0..<4 {
                distancePrices[distanceState][distance] = total + slotPrices[distanceState][code]
            }
        }
        matchPriceCount = 0
    }

    private mutating func fillAlignPrices() {
        for index in 0..<16 { alignPrices[index] = Self.reverseTreePrice(align, 0, 4, index) }
        alignPriceCount = 0
    }

    private func repeats(_ position: Int, _ distance: Int) -> Bool {
        let back = position - distance - 1
        return back >= 0 && data[position] == data[back] && data[position + 1] == data[back + 1]
    }

    // MARK: Parsing

    /// The next symbol at `position` as (back, length): back nil for a
    /// literal, 0-3 for a recent distance, distance - 1 + 4 for a new one.
    mutating func nextSymbol(position: Int) -> (back: Int?, length: Int) {
        if plannedEnd != plannedCurrent {
            let node = nodes[plannedCurrent]
            let length = node.previous - plannedCurrent
            plannedCurrent = node.previous
            return (node.back, length)
        }
        if finder.readAhead == 0 {
            if matchPriceCount >= 1 << 7 { fillDistancePrices() }
            if alignPriceCount >= 16 { fillAlignPrices() }
        }
        var end: Int
        switch start(position) {
        case .decided(let back, let length): return (back, length)
        case .parse(let parseEnd): end = parseEnd
        }
        var reps = self.reps
        var current = 1
        while current < end {
            longest = finder.find()
            matches = finder.matches
            if longest >= LZMAMatchFinder.niceLength { break }
            end = extend(&reps, buffer: finder.readPosition - 1, end: end, position: position + current, current: current,
                         available: min(finder.available + 1, Self.optimumSize - 1 - current))
            current += 1
        }
        return backward(current)
    }

    private enum Start {
        case decided(back: Int?, length: Int)
        case parse(Int)
    }

    /// The first position of a parse (the platform's helper1): an immediate
    /// decision, or `.parse(end)` with nodes 1 ... end priced.
    private mutating func start(_ position: Int) -> Start {
        let mainLength: Int
        if finder.readAhead == 0 {
            mainLength = finder.find()
            matches = finder.matches
        } else {
            mainLength = longest
        }
        let available = min(finder.available + 1, LZMAMatchFinder.maxMatch)
        if available < 2 {
            return .decided(back: nil, length: 1)
        }
        let buffer = finder.readPosition - 1
        var repLengths = [0, 0, 0, 0]
        var best = 0
        for index in 0..<4 where repeats(buffer, reps[index]) {
            repLengths[index] = finder.matchLength(buffer - reps[index] - 1, buffer, from: 2, limit: available)
            if repLengths[index] > repLengths[best] { best = index }
        }
        if repLengths[best] >= LZMAMatchFinder.niceLength {
            finder.skip(repLengths[best] - 1)
            return .decided(back: best, length: repLengths[best])
        }
        if mainLength >= LZMAMatchFinder.niceLength {
            finder.skip(mainLength - 1)
            return .decided(back: matches[matches.count - 1].distance + 4, length: mainLength)
        }
        let byte = data[buffer]
        let matchByte = data[buffer - reps[0] - 1]
        if mainLength < 2 && byte != matchByte && repLengths[best] < 2 {
            return .decided(back: nil, length: 1)
        }
        nodes[0].state = state
        let positionState = position & 3
        nodes[1].price = Self.price0(isMatch[state * 16 + positionState])
            + literalPrice(data[buffer - 1], matchMode: state >= 7, matchByte, byte)
        nodes[1].back = nil
        nodes[1].previousIsLiteral = false
        let matchPrice = Self.price1(isMatch[state * 16 + positionState])
        let repMatchPrice = matchPrice + Self.price1(isRep[state])
        if matchByte == byte {
            let price = repMatchPrice + shortRepPrice(state, positionState)
            if price < nodes[1].price {
                nodes[1].price = price
                nodes[1].back = 0
                nodes[1].previousIsLiteral = false
            }
        }
        let end = max(mainLength, repLengths[best])
        if end < 2 {
            return .decided(back: nodes[1].back, length: 1)
        }
        nodes[1].previous = 0
        nodes[0].reps = reps
        for length in stride(from: end, through: 2, by: -1) { nodes[length].price = Self.infinity }
        for index in 0..<4 {
            var length = repLengths[index]
            guard length >= 2 else { continue }
            let price = repMatchPrice + pureRepPrice(index, state, positionState)
            repeat {
                let total = price + self.repLengths.price(length, positionState)
                if total < nodes[length].price {
                    nodes[length].price = total
                    nodes[length].previous = 0
                    nodes[length].back = index
                    nodes[length].previousIsLiteral = false
                }
                length -= 1
            } while length >= 2
        }
        let normalMatchPrice = matchPrice + Self.price0(isRep[state])
        var length = repLengths[0] >= 2 ? repLengths[0] + 1 : 2
        if length <= mainLength {
            var index = 0
            while length > matches[index].length { index += 1 }
            while true {
                let distance = matches[index].distance
                let total = normalMatchPrice + distanceLengthPrice(distance, length, positionState)
                if total < nodes[length].price {
                    nodes[length].price = total
                    nodes[length].previous = 0
                    nodes[length].back = distance + 4
                    nodes[length].previousIsLiteral = false
                }
                if length == matches[index].length {
                    index += 1
                    if index == matches.count { break }
                }
                length += 1
            }
        }
        return .parse(end)
    }

    private mutating func extendEnd(_ end: inout Int, to target: Int) {
        while end < target {
            end += 1
            nodes[end].price = Self.infinity
        }
    }

    /// Prices the options from node `current` (the platform's helper2).
    private mutating func extend(
        _ reps: inout [Int], buffer: Int, end endIn: Int, position: Int, current: Int, available availableFull: Int
    ) -> Int {
        var end = endIn
        var matchCount = matches.count
        var newLength = longest
        var previous = nodes[current].previous
        var state: Int
        if nodes[current].previousIsLiteral {
            previous -= 1
            if nodes[current].previousTwo {
                state = nodes[nodes[current].positionBeforeTwo].state
                state = nodes[current].backBeforeTwo < 4 ? Self.afterRep(state) : Self.afterMatch(state)
            } else {
                state = nodes[previous].state
            }
            state = Self.afterLiteral(state)
        } else {
            state = nodes[previous].state
        }
        if previous == current - 1 {
            state = nodes[current].back == 0 ? Self.afterShortRep(state) : Self.afterLiteral(state)
        } else {
            let back: Int
            if nodes[current].previousIsLiteral && nodes[current].previousTwo {
                previous = nodes[current].positionBeforeTwo
                back = nodes[current].backBeforeTwo
                state = Self.afterRep(state)
            } else {
                back = nodes[current].back ?? 0
                state = back < 4 ? Self.afterRep(state) : Self.afterMatch(state)
            }
            let earlier = nodes[previous].reps
            if back < 4 {
                reps[0] = earlier[back]
                for index in 1..<4 { reps[index] = index <= back ? earlier[index - 1] : earlier[index] }
            } else {
                reps = [back - 4, earlier[0], earlier[1], earlier[2]]
            }
        }
        nodes[current].state = state
        nodes[current].reps = reps
        let currentPrice = nodes[current].price
        let byte = data[buffer]
        let matchByte = data[buffer - reps[0] - 1]
        let positionState = position & 3
        let literalTotal = currentPrice + Self.price0(isMatch[state * 16 + positionState])
            + literalPrice(data[buffer - 1], matchMode: state >= 7, matchByte, byte)
        var nextIsLiteral = false
        if literalTotal < nodes[current + 1].price {
            nodes[current + 1].price = literalTotal
            nodes[current + 1].previous = current
            nodes[current + 1].back = nil
            nodes[current + 1].previousIsLiteral = false
            nextIsLiteral = true
        }
        let matchPrice = currentPrice + Self.price1(isMatch[state * 16 + positionState])
        let repMatchPrice = matchPrice + Self.price1(isRep[state])
        if matchByte == byte && !(nodes[current + 1].previous < current && nodes[current + 1].back == 0) {
            let price = repMatchPrice + shortRepPrice(state, positionState)
            if price <= nodes[current + 1].price {
                nodes[current + 1].price = price
                nodes[current + 1].previous = current
                nodes[current + 1].back = 0
                nodes[current + 1].previousIsLiteral = false
                nextIsLiteral = true
            }
        }
        guard availableFull >= 2 else { return end }
        let available = min(availableFull, LZMAMatchFinder.niceLength)
        let nice = LZMAMatchFinder.niceLength

        if !nextIsLiteral && matchByte != byte {
            let back = buffer - reps[0] - 1
            let test = finder.matchLength(back, buffer, from: 1, limit: min(availableFull, nice + 1)) - 1
            if test >= 2 {
                let state2 = Self.afterLiteral(state)
                let nextState = (position + 1) & 3
                let nextRepMatchPrice = literalTotal + Self.price1(isMatch[state2 * 16 + nextState])
                    + Self.price1(isRep[state2])
                let offset = current + 1 + test
                extendEnd(&end, to: offset)
                let total = nextRepMatchPrice + repPrice(0, test, state2, nextState)
                if total < nodes[offset].price {
                    nodes[offset].price = total
                    nodes[offset].previous = current + 1
                    nodes[offset].back = 0
                    nodes[offset].previousIsLiteral = true
                    nodes[offset].previousTwo = false
                }
            }
        }

        var startLength = 2
        for index in 0..<4 where repeats(buffer, reps[index]) {
            let back = buffer - reps[index] - 1
            var test = finder.matchLength(back, buffer, from: 2, limit: available)
            extendEnd(&end, to: current + test)
            let testLength = test
            let price = repMatchPrice + pureRepPrice(index, state, positionState)
            repeat {
                let total = price + repLengths.price(test, positionState)
                if total < nodes[current + test].price {
                    nodes[current + test].price = total
                    nodes[current + test].previous = current
                    nodes[current + test].back = index
                    nodes[current + test].previousIsLiteral = false
                }
                test -= 1
            } while test >= 2
            test = testLength
            if index == 0 { startLength = test + 1 }
            var test2 = test + 1
            let limit = min(availableFull, test2 + nice)
            if test2 < limit { test2 = finder.matchLength(back, buffer, from: test2, limit: limit) }
            test2 -= test + 1
            if test2 >= 2 {
                var state2 = Self.afterRep(state)
                var nextState = (position + test) & 3
                let withLiteral = price + repLengths.price(test, positionState)
                    + Self.price0(isMatch[state2 * 16 + nextState])
                    + literalPrice(data[buffer + test - 1], matchMode: true, data[back + test], data[buffer + test])
                state2 = Self.afterLiteral(state2)
                nextState = (position + test + 1) & 3
                let nextRepMatchPrice = withLiteral + Self.price1(isMatch[state2 * 16 + nextState])
                    + Self.price1(isRep[state2])
                let offset = current + test + 1 + test2
                extendEnd(&end, to: offset)
                let total = nextRepMatchPrice + repPrice(0, test2, state2, nextState)
                if total < nodes[offset].price {
                    nodes[offset].price = total
                    nodes[offset].previous = current + test + 1
                    nodes[offset].back = 0
                    nodes[offset].previousIsLiteral = true
                    nodes[offset].previousTwo = true
                    nodes[offset].positionBeforeTwo = current
                    nodes[offset].backBeforeTwo = index
                }
            }
        }

        if newLength > available {
            newLength = available
            matchCount = 0
            while newLength > matches[matchCount].length { matchCount += 1 }
            matches[matchCount].length = newLength
            matchCount += 1
        }
        if newLength >= startLength {
            let normalMatchPrice = matchPrice + Self.price0(isRep[state])
            extendEnd(&end, to: current + newLength)
            var index = 0
            while startLength > matches[index].length { index += 1 }
            var test = startLength
            while true {
                let distance = matches[index].distance
                let total = normalMatchPrice + distanceLengthPrice(distance, test, positionState)
                if total < nodes[current + test].price {
                    nodes[current + test].price = total
                    nodes[current + test].previous = current
                    nodes[current + test].back = distance + 4
                    nodes[current + test].previousIsLiteral = false
                }
                if test == matches[index].length {
                    let back = buffer - distance - 1
                    var test2 = test + 1
                    let limit = min(availableFull, test2 + nice)
                    if test2 < limit { test2 = finder.matchLength(back, buffer, from: test2, limit: limit) }
                    test2 -= test + 1
                    if test2 >= 2 {
                        var state2 = Self.afterMatch(state)
                        var nextState = (position + test) & 3
                        let withLiteral = total + Self.price0(isMatch[state2 * 16 + nextState])
                            + literalPrice(data[buffer + test - 1], matchMode: true, data[back + test], data[buffer + test])
                        state2 = Self.afterLiteral(state2)
                        nextState = (nextState + 1) & 3
                        let nextRepMatchPrice = withLiteral + Self.price1(isMatch[state2 * 16 + nextState])
                            + Self.price1(isRep[state2])
                        let offset = current + test + 1 + test2
                        extendEnd(&end, to: offset)
                        let combined = nextRepMatchPrice + repPrice(0, test2, state2, nextState)
                        if combined < nodes[offset].price {
                            nodes[offset].price = combined
                            nodes[offset].previous = current + test + 1
                            nodes[offset].back = 0
                            nodes[offset].previousIsLiteral = true
                            nodes[offset].previousTwo = true
                            nodes[offset].positionBeforeTwo = current
                            nodes[offset].backBeforeTwo = distance + 4
                        }
                    }
                    index += 1
                    if index == matchCount { break }
                }
                test += 1
            }
        }
        return end
    }

    private mutating func backward(_ start: Int) -> (back: Int?, length: Int) {
        var current = start
        plannedEnd = current
        var previousMemory = nodes[current].previous
        var backMemory = nodes[current].back
        repeat {
            if nodes[current].previousIsLiteral {
                nodes[previousMemory].back = nil
                nodes[previousMemory].previousIsLiteral = false
                nodes[previousMemory].previous = previousMemory - 1
                if nodes[current].previousTwo {
                    nodes[previousMemory - 1].previousIsLiteral = false
                    nodes[previousMemory - 1].previous = nodes[current].positionBeforeTwo
                    nodes[previousMemory - 1].back = nodes[current].backBeforeTwo
                }
            }
            let previous = previousMemory
            let backCurrent = backMemory
            backMemory = nodes[previous].back
            previousMemory = nodes[previous].previous
            nodes[previous].back = backCurrent
            nodes[previous].previous = current
            current = previous
        } while current != 0
        plannedCurrent = nodes[0].previous
        return (nodes[0].back, nodes[0].previous)
    }

    // MARK: Symbol coding

    mutating func encodeFirstLiteral(_ coder: inout LZMARangeEncoder) {
        coder.bit(&isMatch, 0, 0)
        coder.tree(&literal, 0, 8, Int(data[0]))
    }

    mutating func encode(_ coder: inout LZMARangeEncoder, back: Int?, length: Int, position: Int) {
        let positionState = position & 3
        let current = finder.readPosition - finder.readAhead
        if let back {
            coder.bit(&isMatch, state * 16 + positionState, 1)
            if back < 4 {
                coder.bit(&isRep, state, 1)
                if back == 0 {
                    coder.bit(&isRep0, state, 0)
                    coder.bit(&isRep0Long, state * 16 + positionState, length != 1 ? 1 : 0)
                } else {
                    let distance = reps[back]
                    coder.bit(&isRep0, state, 1)
                    if back == 1 {
                        coder.bit(&isRep1, state, 0)
                    } else {
                        coder.bit(&isRep1, state, 1)
                        coder.bit(&isRep2, state, back - 2)
                    }
                    reps.remove(at: back)
                    reps.insert(distance, at: 0)
                }
                if length == 1 {
                    state = Self.afterShortRep(state)
                } else {
                    repLengths.encode(&coder, positionState, length)
                    state = Self.afterRep(state)
                }
            } else {
                coder.bit(&isRep, state, 0)
                let distance = back - 4
                state = Self.afterMatch(state)
                matchLengths.encode(&coder, positionState, length)
                let code = Self.distanceSlot(distance)
                coder.tree(&slot, (length < 6 ? length - 2 : 3) * 64, 6, code)
                if code >= 4 {
                    let footer = (code >> 1) - 1
                    let base = (2 | (code & 1)) << footer
                    let reduced = distance - base
                    if code < 14 {
                        coder.reverseTree(&special, base - code - 1, footer, reduced)
                    } else {
                        coder.direct(reduced >> 4, footer - 4)
                        coder.reverseTree(&align, 0, 4, reduced & 15)
                        alignPriceCount += 1
                    }
                }
                reps = [distance, reps[0], reps[1], reps[2]]
                matchPriceCount += 1
            }
        } else {
            coder.bit(&isMatch, state * 16 + positionState, 0)
            let base = Int(data[current - 1] >> 5) * 0x300
            if state < 7 {
                coder.tree(&literal, base, 8, Int(data[current]))
            } else {
                var match = Int(data[current - reps[0] - 1])
                var offset = 0x100
                var symbol = Int(data[current]) | 0x100
                while symbol < 0x10000 {
                    match <<= 1
                    let index = offset + (match & offset) + (symbol >> 8)
                    coder.bit(&literal, base + index, (symbol >> 7) & 1)
                    symbol <<= 1
                    offset &= ~(match ^ symbol)
                }
            }
            state = Self.afterLiteral(state)
        }
        finder.readAhead -= length
    }
}
