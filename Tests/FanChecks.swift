import Foundation

@main
struct FanChecks {
    static func main() {
        // SMC fan types: flt (Apple silicon), fpe2 (Intel), integers.
        precondition(SMCValueDecoder.decode(type: 0x666c7420, bytes: [0, 0xd0, 0x10, 0x45]) == 2317)
        precondition(SMCValueDecoder.decode(type: 0x66706532, bytes: [0x24, 0x34]) == 2317)
        precondition(SMCValueDecoder.decode(type: 0x75693820, bytes: [2]) == 2)
        precondition(SMCValueDecoder.decode(type: 0x75693136, bytes: [0x25, 0x80]) == 9600)
        precondition(SMCValueDecoder.decode(type: 0x75693820, bytes: [2, 0]) == nil)
        precondition(SMCValueDecoder.decode(type: 0x68657820, bytes: [0]) == nil)

        // M5 Pro reading: one fan stopped, the other running.
        let values: [String: Double] = ["FNum": 2, "F0Ac": 0, "F1Ac": 3913]
        let fans = FanSampler.readFans(read: { values[$0] })
        precondition(fans.count == 2)
        precondition(fans[0].isStopped && !fans[1].isStopped && fans[1].rpm == 3913)
        precondition(fans[1].name == "Fan 2")
        precondition(fans[1].maximumRPM == nil && fans[1].fraction == nil, "Without F1Mx, no made-up gauge")

        // M5 Pro range: F<n>Mx = 7,826 rpm. An absurd value is ignored.
        let ranged = FanSampler.readFans(read: { ["FNum": 2, "F0Ac": 3913, "F0Mx": 7826, "F1Ac": 9000, "F1Mx": 0][$0] })
        precondition(ranged[0].maximumRPM == 7826 && ranged[0].fraction == 0.5)
        precondition(ranged[1].maximumRPM == nil && ranged[1].fraction == nil)
        precondition(FanReading(index: 0, rpm: 9000, maximumRPM: 7826).fraction == 1, "Gauge capped at 100%")

        // Mac without fans, or absurd speeds: no tile.
        precondition(FanSampler.readFans(read: { _ in nil }).isEmpty)
        precondition(FanSampler.readFans(read: { ["FNum": 0][$0] }).isEmpty)
        let invalid = FanSampler.readFans(read: { ["FNum": 2, "F0Ac": .nan, "F1Ac": 65535][$0] })
        precondition(invalid.isEmpty)

        // The count at launch, which decides whether the tile exists.
        precondition(FanSampler.count(read: { _ in nil }) == 0, "MacBook Air: no FNum, no tile")
        precondition(FanSampler.count(read: { ["FNum": 0][$0] }) == 0, "FNum zero, no tile")
        precondition(FanSampler.count(read: { ["FNum": 1][$0] }) == 0, "FNum without a readable speed: no empty tile")
        precondition(FanSampler.count(read: { ["FNum": 1, "F0Ac": 0][$0] }) == 1, "A fan stopped while idle counts")
        precondition(FanSampler.count(read: { ["FNum": 2, "F0Ac": 0, "F1Ac": 0][$0] }) == 2, "MacBook Pro with a Pro/Max chip: two")
        let live = FanSampler.count()
        precondition(live == FanSampler().sample().count, "Count at launch matches the reading")
        print("Fans on this Mac: \(live)")

        precondition(Fmt.rpm(2317) == "2,317", Fmt.rpm(2317))
        print("OK: SMC decoding, two fans, Mac without fans and absurd values.")
    }
}
