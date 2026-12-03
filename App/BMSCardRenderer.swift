import CoreGraphics
import CoreText
import Foundation

/// Bitmap renderer shared by the phone and every instrument. No simulated values enter this path.
enum BMSCardRenderer {
    static func lossLines(status: String) -> [String] {
        ["BMS · 无实时数据", ["过期", "断开", "重连"].contains(where: status.contains)
            ? "连接失联，等待恢复" : "等待电池数据"]
    }

    /// 竖版窄卡：固定 228×220 画布，正好落在九号五寸右上角留白区。
    static func render(_ reading: ANTBMSReading?, configuration: ANTBMSCardConfiguration, status: String = "") -> CGImage? {
        if reading == nil, configuration.lossDisplay == .hidden { return nil }
        let width = 228, height = 220
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.setFillColor(CGColor(gray: 0, alpha: configuration.background.opacity))
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: 228, height: 220),
                               cornerWidth: 12, cornerHeight: 12, transform: nil))
        context.fillPath()

        let white = CGColor(gray: 1, alpha: 1), muted = CGColor(gray: 0.80, alpha: 1)
        let orange = CGColor(red: 1, green: 0.7, blue: 0.25, alpha: 1)
        func text(_ string: String, _ rect: CGRect, size: CGFloat, color: CGColor = CGColor(gray: 1, alpha: 1)) {
            var font = CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
            func line(_ font: CTFont) -> CTLine {
                let attributes: [NSAttributedString.Key: Any] = [
                    NSAttributedString.Key(kCTFontAttributeName as String): font,
                    NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
                ]
                return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
            }
            var value = line(font)
            let textWidth = CGFloat(CTLineGetTypographicBounds(value, nil, nil, nil))
            if textWidth > rect.width {
                font = CTFontCreateCopyWithAttributes(font, max(9, size * rect.width / max(1, textWidth)), nil, nil)
                value = line(font)
            }
            context.saveGState()
            context.clip(to: CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
            context.textMatrix = .identity
            context.textPosition = CGPoint(x: rect.minX, y: CGFloat(height) - rect.minY - CTFontGetAscent(font))
            CTLineDraw(value, context)
            context.restoreGState()
        }

        guard let reading else {
            text("BMS · 无实时数据", CGRect(x: 12, y: 92, width: 204, height: 24), size: 15, color: muted)
            text(["过期", "断开", "重连"].contains(where: status.contains) ? "连接失联" : "等待电池数据",
                 CGRect(x: 12, y: 118, width: 204, height: 20), size: 12, color: muted)
            return context.makeImage()
        }

        let state: String
        if reading.hasAlarm { state = "设备告警" }
        else if reading.available.contains("state") {
            state = [1: "静止", 2: "充电", 3: "待机", 4: "放电"][reading.stateCode] ?? "实时"
        } else { state = "实时" }

        text(reading.family.shortName, CGRect(x: 12, y: 8, width: 96, height: 18), size: 13, color: muted)
        text(state, CGRect(x: 116, y: 8, width: 100, height: 18), size: 11,
             color: reading.hasAlarm ? orange : muted)

        let fields = configuration.fields
        if let first = fields.first {
            let metric = first.displayMetric(reading)
            text(metric.value, CGRect(x: 12, y: 28, width: 150, height: 52), size: 44,
                 color: reading.hasAlarm ? orange : white)
            text(metric.unit + " · " + first.title, CGRect(x: 14, y: 80, width: 150, height: 16),
                 size: 11, color: muted)
        }

        var y: CGFloat = 104
        for field in fields.dropFirst() {
            let metric = field.displayMetric(reading)
            text(field.title, CGRect(x: 12, y: y, width: 74, height: 16), size: 11, color: muted)
            text(metric.value + metric.unit, CGRect(x: 92, y: y - 3, width: 124, height: 22),
                 size: 16, color: reading.hasAlarm ? orange : white)
            y += 23
            if y > 196 { break }
        }
        return context.makeImage()
    }
}

extension ANTBMSCardConfiguration.Field {
    func displayMetric(_ reading: ANTBMSReading) -> (value: String, unit: String) {
        let available = reading.available
        switch self {
        case .charge: return (available.contains("charge") ? String(reading.stateOfCharge) : "--", "%")
        case .voltage: return (available.contains("voltage") ? String(format: "%.2f", reading.voltage) : "--", "V")
        case .current: return (available.contains("current") ? String(format: "%+.1f", reading.current) : "--", "A")
        case .power:
            guard available.contains("power") else { return ("--", "W") }
            return abs(Double(reading.power)) >= 1000 ? (String(format: "%.2f", Double(reading.power) / 1000), "kW") : (String(reading.power), "W")
        case .capacitySummary:
            let summary = text(reading)
            return (String(summary.dropLast(2)), "Ah")
        case .capacity: return (available.contains("capacity") ? String(format: "%.2f", reading.capacityAh) : "--", "Ah")
        case .remaining: return (available.contains("remaining") ? String(format: "%.2f", reading.remainingAh) : "--", "Ah")
        case .temperature: return (reading.maximumTemperature.map { String(format: "%.0f", $0) } ?? "--", "°C")
        case .cellDelta: return (reading.cellDelta.map { String(format: "%.0f", $0 * 1000) } ?? "--", "mV")
        }
    }
}
