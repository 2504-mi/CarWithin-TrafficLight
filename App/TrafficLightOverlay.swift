import UIKit
import CoreGraphics
import CoreText
import Foundation

/// 红绿灯倒计时卡片渲染（CoreGraphics 位图，叠加到仪表投屏画面）。
enum TrafficLightRenderer {
    static func render(phase: String, color: CGColor, countdown: Int, distance: Int) -> CGImage? {
        let width = 640, height = 88
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }

        // 半透明黑底圆角卡片
        context.setFillColor(CGColor(gray: 0, alpha: 0.55))
        context.addPath(CGPath(roundedRect: CGRect(x: 0, y: 0, width: width, height: height),
                               cornerWidth: 16, cornerHeight: 16, transform: nil))
        context.fillPath()

        // 灯色圆点（带光晕）
        context.setFillColor(color.copy(alpha: 0.35)!)
        context.fillEllipse(in: CGRect(x: 14, y: 14, width: 60, height: 60))
        context.setFillColor(color)
        context.fillEllipse(in: CGRect(x: 22, y: 22, width: 44, height: 44))

        let white = CGColor(gray: 1, alpha: 1)
        let muted = CGColor(gray: 0.83, alpha: 1)

        drawText(context, "前方路口 · \(phase)", CGRect(x: 88, y: 8, width: 300, height: 30),
                 size: 24, color: white, canvasHeight: height)
        drawText(context, "距路口 \(distance) m", CGRect(x: 88, y: 46, width: 300, height: 30),
                 size: 20, color: muted, canvasHeight: height)
        drawText(context, "\(countdown)", CGRect(x: 430, y: 12, width: 190, height: 64),
                 size: 60, color: color, canvasHeight: height)
        drawText(context, "s", CGRect(x: 590, y: 52, width: 40, height: 22),
                 size: 18, color: muted, canvasHeight: height)

        return context.makeImage()
    }

    private static func drawText(_ context: CGContext, _ string: String, _ rect: CGRect,
                                 size: CGFloat, color: CGColor, canvasHeight: Int) {
        var font = CTFontCreateWithName("Menlo-Bold" as CFString, size, nil)
        func makeLine(_ font: CTFont) -> CTLine {
            let attributes: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
            ]
            return CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attributes))
        }
        var line = makeLine(font)
        let lineWidth = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        if lineWidth > rect.width {
            font = CTFontCreateCopyWithAttributes(font, max(12, size * rect.width / max(1, lineWidth)), nil, nil)
            line = makeLine(font)
        }
        context.saveGState()
        context.clip(to: CGRect(x: rect.minX, y: CGFloat(canvasHeight) - rect.maxY, width: rect.width, height: rect.height))
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: rect.minX, y: CGFloat(canvasHeight) - rect.minY - CTFontGetAscent(font))
        CTLineDraw(line, context)
        context.restoreGState()
    }
}

/// 红绿灯倒计时控制器：模拟信号（红灯 30s / 绿灯 24s / 黄灯 3s 循环），
/// 每秒刷新卡片并回调给投屏输出层。真实数据源可在此替换为百度红绿灯动态查询 API。
final class TrafficLightController: NSObject {
    var onImage: ((CGImage?) -> Void)?
    private var timer: Timer?
    private var phaseIndex = 0
    private var countdown: Double = 30
    private var distance: Double = 180

    private let phases: [(name: String, color: CGColor, duration: Double)] = [
        ("红灯", CGColor(red: 1.00, green: 0.30, blue: 0.36, alpha: 1), 30),
        ("绿灯", CGColor(red: 0.24, green: 0.88, blue: 0.54, alpha: 1), 24),
        ("黄灯", CGColor(red: 1.00, green: 0.77, blue: 0.24, alpha: 1), 3)
    ]

    func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.tick()
        }
        tick()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        countdown -= 1
        if countdown <= 0 {
            phaseIndex = (phaseIndex + 1) % phases.count
            countdown = phases[phaseIndex].duration
        }
        distance -= 3
        if distance < 0 { distance = 200 }
        let phase = phases[phaseIndex]
        onImage?(TrafficLightRenderer.render(phase: phase.name, color: phase.color,
                                             countdown: Int(countdown), distance: Int(distance)))
    }
}
