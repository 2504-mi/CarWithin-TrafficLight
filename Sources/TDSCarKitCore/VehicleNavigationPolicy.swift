import Foundation

enum VehicleNavigationPolicy {
    static func permits(_ frame: VehicleBLEFrame, pairing: Bool, authenticated: Bool, wantsNavigation: Bool) -> Bool {
        guard frame.src == 0x3e else { return false }
        switch (frame.dst, frame.command, frame.index) {
        case (0x04, 0x5b, 0):
            return !authenticated && frame.payload.isEmpty
        case (0x04, 0x5c, 0):
            return pairing && !authenticated && frame.payload.count == 32
        case (0x04, 0x5d, 0):
            return !authenticated && (1...64).contains(frame.payload.count)
        case (0x23, 0x71, 0):
            return authenticated && frame.payload == Data([wantsNavigation ? 1 : 0])
        case (0x23, 0x71, 0x30):
            return authenticated && wantsNavigation && frame.payload == Data([1])
        case (0x23, 0x71, 0xff):
            return authenticated && !wantsNavigation && frame.payload.isEmpty
        // 只读遥测寄存器（DIS 0x01）：速度 0x26 / 电量 0xB5 / 电压 0x33 / 本次里程 0xB9 / 本次时长 0xBA。
        // 必须已完成认证，且只允许发起 2~8 字节的读取，不触碰任何控制寄存器。
        case (0x01, 0x01, 0x26), (0x01, 0x01, 0xb5), (0x01, 0x01, 0x33),
             (0x01, 0x01, 0xb9), (0x01, 0x01, 0xba):
            guard authenticated, frame.payload.count == 1 else { return false }
            return (2...8).contains(Int(frame.payload[frame.payload.startIndex]))
        default:
            return false
        }
    }

    static func isNavigationStartAcknowledgement(_ frame: VehicleBLEFrame) -> Bool {
        frame.src == 0x23 && frame.dst == 0x3e && frame.command == 0x71 && frame.index == 0
            && (frame.payload.isEmpty || frame.payload == Data([0]) || frame.payload == Data([1]))
    }
}
