/// Prices of LZRAVEN model decisions in 1/1024 bit. A probability interval
/// of width w on the 2^14 scale costs `table[w >> 5]`, which is
/// floor(-log2((32i + 16) / 16384) * 1024) for index i below 512 and zero
/// at 512 and above.
enum LZRavenPrice {
    private static let table: [UInt16] = [
        10240, 8616, 7862, 7365, 6993, 6697, 6450, 6239, 6054, 5890, 5742, 5607, 5484, 5370, 5265, 5166,
        5074, 4987, 4905, 4827, 4753, 4683, 4616, 4552, 4490, 4431, 4374, 4319, 4267, 4216, 4166, 4119,
        4073, 4028, 3984, 3942, 3901, 3861, 3822, 3784, 3747, 3711, 3676, 3642, 3608, 3576, 3543, 3512,
        3481, 3451, 3421, 3393, 3364, 3336, 3309, 3282, 3256, 3230, 3204, 3179, 3155, 3130, 3107, 3083,
        3060, 3037, 3015, 2993, 2971, 2950, 2929, 2908, 2887, 2867, 2847, 2827, 2808, 2789, 2770, 2751,
        2733, 2714, 2696, 2679, 2661, 2644, 2626, 2609, 2593, 2576, 2560, 2543, 2527, 2511, 2496, 2480,
        2465, 2450, 2435, 2420, 2405, 2390, 2376, 2361, 2347, 2333, 2319, 2305, 2292, 2278, 2265, 2251,
        2238, 2225, 2212, 2199, 2187, 2174, 2161, 2149, 2137, 2124, 2112, 2100, 2088, 2077, 2065, 2053,
        2042, 2030, 2019, 2008, 1996, 1985, 1974, 1963, 1953, 1942, 1931, 1920, 1910, 1899, 1889, 1879,
        1868, 1858, 1848, 1838, 1828, 1818, 1808, 1798, 1789, 1779, 1770, 1760, 1751, 1741, 1732, 1722,
        1713, 1704, 1695, 1686, 1677, 1668, 1659, 1650, 1641, 1633, 1624, 1615, 1607, 1598, 1590, 1581,
        1573, 1565, 1556, 1548, 1540, 1532, 1523, 1515, 1507, 1499, 1491, 1484, 1476, 1468, 1460, 1452,
        1445, 1437, 1429, 1422, 1414, 1407, 1399, 1392, 1385, 1377, 1370, 1363, 1355, 1348, 1341, 1334,
        1327, 1320, 1313, 1306, 1299, 1292, 1285, 1278, 1271, 1264, 1257, 1251, 1244, 1237, 1231, 1224,
        1217, 1211, 1204, 1198, 1191, 1185, 1179, 1172, 1166, 1159, 1153, 1147, 1141, 1134, 1128, 1122,
        1116, 1110, 1104, 1097, 1091, 1085, 1079, 1073, 1067, 1061, 1056, 1050, 1044, 1038, 1032, 1026,
        1021, 1015, 1009, 1003, 998, 992, 986, 981, 975, 970, 964, 959, 953, 948, 942, 937,
        931, 926, 920, 915, 910, 904, 899, 894, 888, 883, 878, 873, 868, 862, 857, 852,
        847, 842, 837, 832, 827, 822, 817, 812, 807, 802, 797, 792, 787, 782, 777, 772,
        767, 762, 758, 753, 748, 743, 738, 734, 729, 724, 719, 715, 710, 705, 701, 696,
        692, 687, 682, 678, 673, 669, 664, 660, 655, 651, 646, 642, 637, 633, 628, 624,
        620, 615, 611, 606, 602, 598, 593, 589, 585, 581, 576, 572, 568, 564, 559, 555,
        551, 547, 543, 538, 534, 530, 526, 522, 518, 514, 510, 506, 501, 497, 493, 489,
        485, 481, 477, 473, 469, 465, 462, 458, 454, 450, 446, 442, 438, 434, 430, 426,
        423, 419, 415, 411, 407, 403, 400, 396, 392, 388, 385, 381, 377, 373, 370, 366,
        362, 359, 355, 351, 348, 344, 340, 337, 333, 330, 326, 322, 319, 315, 312, 308,
        304, 301, 297, 294, 290, 287, 283, 280, 276, 273, 269, 266, 263, 259, 256, 252,
        249, 245, 242, 239, 235, 232, 228, 225, 222, 218, 215, 212, 208, 205, 202, 198,
        195, 192, 189, 185, 182, 179, 175, 172, 169, 166, 163, 159, 156, 153, 150, 147,
        143, 140, 137, 134, 131, 128, 124, 121, 118, 115, 112, 109, 106, 103, 99, 96,
        93, 90, 87, 84, 81, 78, 75, 72, 69, 66, 63, 60, 57, 54, 51, 48,
        45, 42, 39, 36, 33, 30, 27, 24, 21, 18, 15, 13, 10, 7, 4, 1,
    ]

    static func interval(_ width: UInt32) -> Int {
        let index = Int((width >> 5) & 0x7ff)
        return index < table.count ? Int(table[index]) : 0
    }

    /// The command branch (bit 0) of the binary flag at `index`.
    static func zero(_ tables: [UInt16], _ index: Int) -> Int {
        interval(UInt32(tables[index]))
    }

    /// The literal branch (bit 1) of the binary flag at `index`.
    static func one(_ tables: [UInt16], _ index: Int) -> Int {
        interval(0x4000 &- UInt32(tables[index]))
    }

    static func symbol(_ tables: [UInt16], _ base: Int, _ symbol: Int) -> Int {
        let start = UInt32(tables[base + ((symbol - 1) & 15)] & 0x3fff)
        return interval(UInt32(tables[base + symbol]) &- start)
    }
}

/// Cached length prices, rebuilt at the start of every block and kept
/// current as tokens are coded. The cache is one array of 2048 entries in
/// rows of 64: four recent-distance rows (by position & 3), then a
/// new-distance row for each distance class (0 through 6) and position & 3,
/// starting at entry 256. Entry n of a row prices length n (entries 2
/// through 63). Entry 0 counts the row's updates down from 16: coding a
/// length decrements it and, at zero, rebuilds the row; otherwise a coded
/// length below 64 refreshes just its own entry. Lengths above 63 read on
/// into the following rows, as the platform's parser does.
struct LZRavenCostCaches {
    private(set) var entries = [UInt16](repeating: 0, count: 2048)

    private static func recentRow(_ slot: Int) -> Int { slot * 64 }
    private static func matchRow(_ distanceClass: Int, _ slot: Int) -> Int { 256 + distanceClass * 256 + slot * 64 }

    func recent(_ slot: Int, _ length: Int) -> Int { Int(entries[Self.recentRow(slot) + length]) }
    func match(_ distanceClass: Int, _ slot: Int, _ length: Int) -> Int {
        Int(entries[Self.matchRow(distanceClass, slot) + length])
    }

    private static func recentPrice(_ tables: [UInt16], _ slot: Int, _ length: Int) -> Int {
        typealias Table = LZRavenModel.Table
        if length <= 17 { return LZRavenPrice.symbol(tables, Table.repShortLength + slot * 16, length - 2) }
        let value = length - 18
        let first = Table.repLongLength + slot * 16
        if value <= 9 { return LZRavenPrice.symbol(tables, first, value) }
        let offset = value - 10
        let second = offset < 16 ? Table.repLongExtension : Table.repLongLow + slot * 16
        return LZRavenPrice.symbol(tables, first, 10 + offset >> 4) + LZRavenPrice.symbol(tables, second, offset & 15)
    }

    private static func matchPrice(_ tables: [UInt16], _ distanceClass: Int, _ slot: Int, _ length: Int) -> Int {
        typealias Table = LZRavenModel.Table
        let value = length - 2
        let first = Table.lengthFirst + (distanceClass * 4 + slot) * 16
        if value <= 9 { return LZRavenPrice.symbol(tables, first, value) }
        let offset = value - 10
        let second = offset < 16 ? Table.lengthExtension : Table.lengthLow + slot * 16
        return LZRavenPrice.symbol(tables, first, 10 + offset >> 4) + LZRavenPrice.symbol(tables, second, offset & 15)
    }

    private mutating func rebuildRecent(_ tables: [UInt16], _ slot: Int) {
        let row = Self.recentRow(slot)
        entries[row] = 16
        entries[row + 1] = 0
        for length in 2..<64 { entries[row + length] = UInt16(truncatingIfNeeded: Self.recentPrice(tables, slot, length)) }
    }

    private mutating func rebuildMatch(_ tables: [UInt16], _ distanceClass: Int, _ slot: Int) {
        let row = Self.matchRow(distanceClass, slot)
        entries[row] = 16
        for length in 2..<64 {
            entries[row + length] = UInt16(truncatingIfNeeded: Self.matchPrice(tables, distanceClass, slot, length))
        }
    }

    mutating func rebuild(_ tables: [UInt16]) {
        for slot in 0..<4 {
            rebuildRecent(tables, slot)
            for distanceClass in 0..<7 { rebuildMatch(tables, distanceClass, slot) }
        }
    }

    mutating func didCodeRecent(_ tables: [UInt16], slot: Int, length: Int) {
        let row = Self.recentRow(slot)
        entries[row] &-= 1
        if entries[row] == 0 {
            rebuildRecent(tables, slot)
        } else if length <= 63 {
            entries[row + length] = UInt16(truncatingIfNeeded: Self.recentPrice(tables, slot, length))
        }
    }

    mutating func didCodeMatch(_ tables: [UInt16], distanceClass: Int, slot: Int, length: Int) {
        let row = Self.matchRow(distanceClass, slot)
        entries[row] &-= 1
        if entries[row] == 0 {
            rebuildMatch(tables, distanceClass, slot)
        } else if length <= 63 {
            entries[row + length] = UInt16(truncatingIfNeeded: Self.matchPrice(tables, distanceClass, slot, length))
        }
    }
}
