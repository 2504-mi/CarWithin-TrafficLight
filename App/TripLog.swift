import Foundation

/// 一次骑行的记录。
struct TripRecord: Codable {
    var id: String
    var startedAt: Date
    var duration: TimeInterval
    var distanceKm: Double
    var avgSpeedKmh: Double
    var maxSpeedKmh: Double
}

/// 骑行记录存储：本机 UserDefaults，最近 100 条。
enum TripStore {
    private static let key = "tripRecords.v1"
    private static let limit = 100

    static func load() -> [TripRecord] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([TripRecord].self, from: data) else { return [] }
        return list
    }

    static func append(_ record: TripRecord) {
        var list = load()
        list.insert(record, at: 0)
        if list.count > limit { list = Array(list.prefix(limit)) }
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func count() -> Int { load().count }

    /// 供设置页显示的纯文本摘要。
    static func summaryText() -> String {
        let list = load()
        guard !list.isEmpty else {
            return "还没有骑行记录。\n\n结束一次投屏后，本次的里程、时长、均速与最高速会自动记录在这里。"
        }
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        var lines: [String] = []
        var totalKm = 0.0
        var totalSeconds = 0.0
        for record in list {
            totalKm += record.distanceKm
            totalSeconds += record.duration
            let minutes = Int(record.duration) / 60
            let seconds = Int(record.duration) % 60
            lines.append(String(
                format: "%@   %5.2f km   %d:%02d   均 %.0f · 最高 %.0f km/h",
                formatter.string(from: record.startedAt),
                record.distanceKm,
                minutes, seconds,
                record.avgSpeedKmh,
                record.maxSpeedKmh))
        }
        let head = String(format: "共 %d 次 · 累计 %.2f km · 共 %d 小时 %d 分\n\n",
                          list.count, totalKm, Int(totalSeconds) / 3600, (Int(totalSeconds) % 3600) / 60)
        return head + lines.joined(separator: "\n")
    }
}
