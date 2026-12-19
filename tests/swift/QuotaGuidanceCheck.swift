import Foundation

@main
struct QuotaGuidanceCheck {
    static func main() throws {
        let pace = QuotaPace(start: 0, end: 172800, now: 43200, used: 50, tokens: 300, capacity: 600)!
        precondition(pace.remaining == 300 && pace.daily == 200 && pace.exhaustion == 86400 && pace.elapsed == 25)
        precondition(pace.status == .early(86400))
        let slow = QuotaPace(start: 0, end: 1000, now: 180, used: 3, tokens: 300, capacity: 10000)!
        precondition(slow.status == .withinBudget && slow.elapsed == 18)
        for (used, expected): (Double, QuotaPace.Status) in [
            (18, .onPace), (18.49, .onPace), (18.5, .early(972)), (99.999, .imminent), (100, .exhausted)
        ] {
            let sample = QuotaPace(start: 0, end: 1000, now: 180, used: used, tokens: 300, capacity: nil)!
            precondition(sample.status == expected)
        }
        precondition(QuotaPace.percentage(0.001) == "<0.1%" && QuotaPace.percentage(99.999) == ">99.9%")
        precondition(QuotaPace.percentage(100) == "100.0%" && QuotaPace.percentage(18) == "18.0%")
        precondition(QuotaPace(start: 0, end: 100, now: 50, used: .nan, tokens: 0, capacity: nil) == nil)
        precondition(QuotaPace(start: 0, end: 100, now: 100, used: 1, tokens: 1, capacity: nil) == nil)
        let sparse = QuotaPace(start: 0, end: 100, now: 50, used: 0, tokens: 0, capacity: nil)!
        precondition(sparse.remaining == nil && sparse.exhaustion == nil)
        precondition(QuotaAlerts.parse("5， 10,20,5") == [20,10,5])
        for invalid in ["", "0", "101", "1,,3", "oops"] { precondition(QuotaAlerts.parse(invalid) == nil) }
        var alerts = QuotaAlerts()
        func read(_ value: Double, _ time: Int, reset: Int = 200, stale: Bool = false, authorized: Bool = true, key: String = "account") -> QuotaAlerts.Event? {
            alerts.read(key: key, remaining: value, reset: reset, sampled: time, now: max(100,time), stale: stale, thresholds: [20,10,5], authorized: authorized)
        }
        precondition(read(30,100) == nil)
        precondition(read(7,101,stale:true) == nil)
        precondition(read(7,102) == .low(10))
        alerts = try JSONDecoder().decode(QuotaAlerts.self, from: JSONEncoder().encode(alerts))
        precondition(read(30,103) == nil && read(9,104) == nil)
        precondition(read(4,105) == .low(5))
        precondition(read(100,104,reset:300) == nil && read(100,106,reset:300,stale:true) == nil)
        precondition(read(100,201,reset:300) == .full && read(100,202,reset:300) == nil)
        precondition(read(1,203,reset:300,authorized:false) == nil)
        precondition(read(100,301,reset:400,key:"other") == nil)
        precondition(read(100,401,reset:400,key:"expired") == nil)
        precondition(read(25,402,reset:500,key:"custom") == nil)
        precondition(alerts.read(key: "custom", remaining: 22, reset: 500, sampled: 403, now: 403,
                                 stale: false, thresholds: [23], authorized: true) == .low(23))
        precondition(alerts.read(key: "custom", remaining: 100, reset: 5000, sampled: 501, now: 2500,
                                 stale: false, thresholds: [23], authorized: true) == nil)
        precondition(read(99.99,510,reset:600,key:"custom") == nil)
        precondition(read(99,511,reset:600,key:"custom") == nil)
        precondition(read(9,512,reset:600,key:"custom") == .low(10))
        let short = QuotaPace(start: 10, end: 80, now: 50, used: 10, tokens: 30, capacity: 300)!
        precondition(short.exhaustion == nil && short.daily == 270)
        var display = QuotaDigits()
        func show(_ n: Double, _ end: Int = 1, decimal: Bool = false) -> String {
            display.number(n, key: "week", reset: end, decimal: decimal)
        }
        precondition(show(42.49) == "42" && show(42.51) == "42" && show(42.9) == "43")
        precondition(show(42.49,2) == "42" && show(42.49,2,decimal:true) == "42.5")
        precondition(show(100,2) == "100")
        precondition(show(0.1) == "<1" && show(0) == "0")
        precondition(show(89.94,3,decimal:true) == "89.9" && show(89.96,3,decimal:true) == "89.9")
        print("quota guidance checks passed")
    }
}
