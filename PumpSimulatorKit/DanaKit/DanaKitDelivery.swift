import Foundation

/// What the simulated Dana delivers and remembers: basal and temporary basal over time, boluses, the day's totals, and
/// the history records the driver reads back. Everything is changed on the pump's queue (`DanaKitPumpManager.queue`).
///
/// A real Dana keeps the day's total on its status screen and one daily record per finished day; it keeps no running
/// total. `delivered` is the simulator's own, for test scripts: what the pump has given since it was set up.
struct DanaKitHistoryRecord: Codable {
    static let bolus: UInt8 = 0x02
    static let daily: UInt8 = 0x03
    static let suspend: UInt8 = 0x09

    let code: UInt8
    let date: Date
    /// Bolus: duration in minutes (low part); daily: unused
    var param7: UInt8 = 0
    /// Bolus: type in the high nibble (0x80 a step bolus), duration hours in the low
    var param8: UInt8 = 0
    /// Bolus: units × 100; suspend: 1 on, 0 off
    var value: UInt16 = 0
    /// Daily: basal and bolus totals × 100
    var dailyBasal: UInt16 = 0
    var dailyBolus: UInt16 = 0
}

final class DanaKitDelivery: Codable {
    /// Units given since the pump was set up (basal and bolus)
    private(set) var delivered: Double = 0
    /// The day the totals below are for (start of day, local time)
    private(set) var today: Date = Calendar.current.startOfDay(for: Date())
    private(set) var todayBasal: Double = 0
    private(set) var todayBolus: Double = 0
    /// Basal is integrated up to here
    private(set) var basalUpTo = Date()
    private(set) var records: [DanaKitHistoryRecord] = []

    private static let maxRecords = 3000

    init() {}

    var todayTotal: Double {
        todayBasal + todayBolus
    }

    /// Basal given from `basalUpTo` to `now`, at the rate each moment had; a day's totals close at midnight
    func advance(to now: Date, rate: (Date) -> Double) {
        var t = basalUpTo
        while t < now {
            let midnight = Calendar.current.date(byAdding: .day, value: 1, to: today)!
            let nextHour = Calendar.current.nextDate(
                after: t,
                matching: DateComponents(minute: 0, second: 0),
                matchingPolicy: .nextTime
            ) ?? now
            let end = min(now, midnight, nextHour)
            let units = rate(t) * end.timeIntervalSince(t) / 3600
            delivered += units
            todayBasal += units
            t = end
            if t >= midnight {
                closeDay()
            }
        }
        basalUpTo = now
    }

    /// Part of a bolus went in
    func bolusDelivered(_ units: Double) {
        delivered += units
        todayBolus += units
    }

    func recordBolus(units: Double, startedAt: Date, duration: TimeInterval) {
        let minutes = Int((duration / 60).rounded())
        append(DanaKitHistoryRecord(
            code: DanaKitHistoryRecord.bolus,
            date: startedAt,
            param7: UInt8(minutes % 60),
            param8: 0x80 | UInt8(min(minutes / 60, 15)),
            value: UInt16((units * 100).rounded())
        ))
    }

    func recordSuspend(_ on: Bool, at date: Date) {
        append(DanaKitHistoryRecord(code: DanaKitHistoryRecord.suspend, date: date, value: on ? 1 : 0))
    }

    /// The records after `from`, of the given codes (nil: all), oldest first
    func records(after from: Date?, codes: Set<UInt8>?) -> [DanaKitHistoryRecord] {
        records.filter { record in
            (from.map { record.date > $0 } ?? true) && (codes.map { $0.contains(record.code) } ?? true)
        }
    }

    /// A new pump: nothing given, no history
    func reset(at now: Date = Date()) {
        delivered = 0
        todayBasal = 0
        todayBolus = 0
        today = Calendar.current.startOfDay(for: now)
        basalUpTo = now
        records = []
    }

    private func closeDay() {
        append(DanaKitHistoryRecord(
            code: DanaKitHistoryRecord.daily,
            date: today,
            dailyBasal: UInt16((todayBasal * 100).rounded()),
            dailyBolus: UInt16((todayBolus * 100).rounded())
        ))
        today = Calendar.current.date(byAdding: .day, value: 1, to: today)!
        todayBasal = 0
        todayBolus = 0
    }

    private func append(_ record: DanaKitHistoryRecord) {
        records.append(record)
        if records.count > Self.maxRecords {
            records.removeFirst(records.count - Self.maxRecords)
        }
    }
}

extension DanaKitHistoryRecord {
    /// The 10 bytes a Dana sends for a record: code, date and time (6), then two parameters and a value; a daily record
    /// carries its date in 3 bytes and the two totals after it
    func bytes(usingUtc: Bool) -> Data {
        var calendar = Calendar(identifier: .gregorian)
        // A day's record carries the pump's own day; the others a time, in UTC where the driver asked for it
        calendar.timeZone = usingUtc && code != Self.daily ? TimeZone(identifier: "UTC")! : TimeZone.current
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        var data = Data([code, UInt8((c.year! - 2000) & 0xFF), UInt8(c.month!), UInt8(c.day!)])
        if code == Self.daily {
            data.append(contentsOf: [
                UInt8(dailyBasal >> 8),
                UInt8(dailyBasal & 0xFF),
                UInt8(dailyBolus >> 8),
                UInt8(dailyBolus & 0xFF),
                0,
                0,
            ])
        } else {
            data.append(contentsOf: [
                UInt8(c.hour!),
                UInt8(c.minute!),
                param7,
                param8,
                UInt8(value >> 8),
                UInt8(value & 0xFF),
            ])
        }
        return data
    }
}
