import CoreGraphics
import CoreImage
import CoreText
import Foundation

/// 仪表罩数据。
struct DashboardTelemetry {
    var speed: Double = 0
    var speedLimit: Int = 25
    var gear: String = "D"
    var soc: Double = 0
    var voltage: Double = 0
    var current: Double = 0
    var temperature: Double = 0
    var range: Double = 0
    var hasBMS: Bool = false
    var clock: String = ""
    var odo: Double = 0
    var altitude: Double = 0
    var tripMinutes: Int = 0
    /// 本次骑行累计秒数（用于表盘中央「骑了多久」）。
    var rideSeconds: Double = 0
    var avgSpeed: Double = 0
    /// 0…1，氮气强度（猛烈加速时抬升）。
    var boost: Double = 0
    /// 动效相位（秒），驱动粒子与闪烁。
    var boostPhase: Double = 0
    /// 定位状态文案（GPS 12 km/h / 无信号 / 未授权），空则不显示。
    var gpsStatus: String = ""
    /// 累计总里程（km），跨次骑行持久化。
    var totalOdo: Double = 0
}

/// 仪表罩：整块深色面板盖在 CarPlay 上，中间羽化镂空露出地图。
///
/// 布局常量参考 NinebotDash 在真机测得的九号 5 寸遮挡区（848×480）：
/// - 顶部状态栏 (0,0,848,48)
/// - 右上浮窗 (616,48,228,220)
/// 这两块会被车机原生 UI 覆盖，所以罩上不放置任何内容。
enum DashboardOverlayRenderer {
    static let designWidth: CGFloat = 848
    static let designHeight: CGFloat = 480

    /// 车机原生遮挡区（不要放内容）。
    static let topStatusBar = CGRect(x: 0, y: 0, width: 848, height: 48)
    static let topRightFloatingBox = CGRect(x: 616, y: 48, width: 228, height: 220)

    /// 中间镂空窗口。
    static let window = CGRect(x: 278, y: 95, width: 291, height: 290)
    static let feather: CGFloat = 34
    /// 音乐条：顶部正中间。
    static let musicBar = CGRect(x: 244, y: 6, width: 360, height: 44)
    /// BMS 条：底部通栏（放大）。
    static let bmsBar = CGRect(x: 16, y: 408, width: 816, height: 60)

    /// 车速表（直径 300，比上一版 172 放大约 1.8 倍）。
    static let dialCenter = CGPoint(x: 166, y: 240)
    static let dialRadius: CGFloat = 150

    private static let boostPurple = (r: 0.62, g: 0.30, b: 1.0)

    static func render(size: CGSize, telemetry t: DashboardTelemetry) -> CGImage? {
        let width = Int(size.width)
        let height = Int(size.height)
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height,
                                      bitsPerComponent: 8, bytesPerRow: width * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { return nil }

        let scale = CGFloat(width) / designWidth
        context.scaleBy(x: scale, y: scale)

        // 1) 罩底
        context.setFillColor(cgba(0.024, 0.031, 0.043, 1))
        context.fill(CGRect(x: 0, y: 0, width: designWidth, height: designHeight))
        let topColors = [cgba(1, 1, 1, 0.04), cgba(1, 1, 1, 0)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: topColors, locations: [0, 1]) {
            context.drawLinearGradient(g, start: CGPoint(x: designWidth / 2, y: designHeight),
                                       end: CGPoint(x: designWidth / 2, y: designHeight - 80), options: [])
        }

        // 2) 顶部音乐条 + 左右角信息（BMS 走 CarWithin 自带卡片，不在这里画）
        drawTopCorners(context, t: t)
        drawMusicBar(context, t: t)

        // 3) 车速表（完整绘制，后面用蒙版统一抠窗口）
        drawSpeedDial(context, t: t)

        // 4) 全屏边缘紫色警报（加速时才出现）
        drawEdgeAlert(context, boost: t.boost, phase: t.boostPhase,
                      width: designWidth, height: designHeight)

        // 5) 用高斯模糊蒙版挖出羽化窗口
        guard let base = context.makeImage() else { return nil }
        return windowMasked(base, pixelSize: CGSize(width: width, height: height))
    }

    // MARK: - 镂空窗口

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// 生成高斯羽化蒙版并应用到罩上：窗口内透明，边缘平滑过渡。
    /// 车速表与底部两条要在模糊之后再补白，否则会被窗口边缘的模糊扩散削弱。
    private static func windowMasked(_ image: CGImage, pixelSize: CGSize) -> CGImage? {
        let w = Int(pixelSize.width)
        let h = Int(pixelSize.height)
        guard w > 0, h > 0,
              let maskCtx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return image }

        let s = pixelSize.width / designWidth

        // 白 = 保留罩，黑 = 挖空
        maskCtx.setFillColor(CGColor(gray: 1, alpha: 1))
        maskCtx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        let rect = CGRect(x: window.minX * s,
                          y: (designHeight - window.maxY) * s,
                          width: window.width * s,
                          height: window.height * s)
        maskCtx.setFillColor(CGColor(gray: 0, alpha: 1))
        maskCtx.addPath(CGPath(roundedRect: rect, cornerWidth: 30 * s, cornerHeight: 30 * s, transform: nil))
        maskCtx.fillPath()

        guard let maskCG = maskCtx.makeImage() else { return image }

        // 保护层：透明底 + 白色车速表圆 + 白色信息带（模糊之后叠加，保证不被削）
        let protectCtx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                   bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                   bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        var protectCI = CIImage.empty()
        if let pc = protectCtx {
            pc.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            let dialRect = CGRect(x: (dialCenter.x - dialRadius - 12) * s,
                                  y: (designHeight - dialCenter.y - dialRadius - 12) * s,
                                  width: (dialRadius + 12) * 2 * s,
                                  height: (dialRadius + 12) * 2 * s)
            pc.fillEllipse(in: dialRect)
            let musicRect = CGRect(x: (musicBar.minX - 6) * s,
                                   y: (designHeight - musicBar.maxY - 6) * s,
                                   width: (musicBar.width + 12) * s,
                                   height: (musicBar.height + 12) * s)
            pc.fill(musicRect)
            if let pcg = pc.makeImage() { protectCI = CIImage(cgImage: pcg) }
        }

        let extent = CGRect(x: 0, y: 0, width: pixelSize.width, height: pixelSize.height)
        // clampedToExtent 防止模糊在画面边界按透明取样，否则整屏四周会多出一圈羽化
        let blurred = CIImage(cgImage: maskCG)
            .clampedToExtent()
            .applyingGaussianBlur(sigma: feather * s * 0.55)
            .cropped(to: extent)
        let combinedMask = protectCI.composited(over: blurred).cropped(to: extent)
        let shield = CIImage(cgImage: image)
        let blended = shield.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputMaskImageKey: combinedMask,
            kCIInputBackgroundImageKey: CIImage.empty()
        ]).cropped(to: extent)
        return ciContext.createCGImage(blended, from: extent) ?? image
    }

    // MARK: - 车速表

    private static func drawSpeedDial(_ ctx: CGContext, t: DashboardTelemetry) {
        let center = dialCenter
        let radius = dialRadius

        // 表盘底（近乎不透明，避免地图透上来干扰读数）
        let bgColors = [cgba(0.07, 0.085, 0.115, 0.97), cgba(0.035, 0.045, 0.06, 0.97)] as CFArray
        ctx.saveGState()
        ctx.addEllipse(in: flip(CGRect(x: center.x - radius - 12, y: center.y - radius - 12,
                                       width: (radius + 12) * 2, height: (radius + 12) * 2)))
        ctx.clip()
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0, 1]) {
            ctx.drawLinearGradient(g,
                                   start: flipPoint(CGPoint(x: center.x, y: center.y - radius)),
                                   end: flipPoint(CGPoint(x: center.x, y: center.y + radius)), options: [])
        }
        ctx.restoreGState()

        // 外圈描边
        ctx.setStrokeColor(cgba(1, 1, 1, 0.10))
        ctx.setLineWidth(1.2)
        ctx.strokeEllipse(in: flip(CGRect(x: center.x - radius - 12, y: center.y - radius - 12,
                                          width: (radius + 12) * 2, height: (radius + 12) * 2)))

        let start = CGFloat.pi * 1.25
        let end = -CGFloat.pi * 0.25
        let value = min(max(t.speed, 0), 180) / 180

        // 速度弧底
        ctx.setLineCap(.round)
        ctx.setLineWidth(9)
        ctx.setStrokeColor(cgba(1, 1, 1, 0.08))
        ctx.addArc(center: flipPoint(center), radius: radius - 16, startAngle: start, endAngle: end, clockwise: false)
        ctx.strokePath()

        // 速度弧进度
        if value > 0.004 {
            ctx.saveGState()
            let colors = [cgba(0.20, 0.92, 0.86, 1), cgba(0.16, 0.55, 0.95, 1)] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                ctx.addArc(center: flipPoint(center), radius: radius - 16, startAngle: start,
                           endAngle: start + (end - start) * value, clockwise: false)
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.drawLinearGradient(g,
                                       start: flipPoint(CGPoint(x: center.x - radius, y: center.y + radius)),
                                       end: flipPoint(CGPoint(x: center.x + radius, y: center.y - radius)),
                                       options: [])
            }
            ctx.restoreGState()
        }

        // 刻度：0–180，每 10 一格，每 20 一主刻度带数字
        for i in 0...18 {
            let angle = start + (end - start) * CGFloat(i) / 18
            let major = i % 2 == 0
            let outer = radius - 26
            let inner = outer - (major ? 14 : 7)
            ctx.setLineWidth(major ? 2 : 1)
            ctx.setStrokeColor(cgba(1, 1, 1, major ? 0.55 : 0.18))
            ctx.move(to: flipPoint(CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner)))
            ctx.addLine(to: flipPoint(CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer)))
            ctx.strokePath()

            if major {
                let r = outer - 26
                drawText(ctx, "\(i * 10)",
                         at: CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r),
                         size: 12, weight: .medium, color: cgba(1, 1, 1, 0.55), anchor: .center)
            }
        }

        // 指针
        let angle = start + (end - start) * value
        ctx.saveGState()
        let c = flipPoint(center)
        ctx.translateBy(x: c.x, y: c.y)
        ctx.rotate(by: angle)
        ctx.setFillColor(t.boost > 0.3
                         ? cgba(boostPurple.r, boostPurple.g, boostPurple.b, 1)
                         : cgba(1.0, 0.28, 0.34, 1))
        ctx.beginPath()
        ctx.move(to: CGPoint(x: radius - 34, y: 0))
        ctx.addLine(to: CGPoint(x: -10, y: -6))
        ctx.addLine(to: CGPoint(x: -10, y: 6))
        ctx.closePath()
        ctx.fillPath()
        ctx.restoreGState()

        // 中心读数
        drawText(ctx, String(format: "%.0f", t.speed), at: CGPoint(x: center.x, y: center.y - 50),
                 size: 60, weight: .bold, color: cgba(1, 1, 1, 1), anchor: .center)
        drawText(ctx, "km/h", at: CGPoint(x: center.x, y: center.y + 10),
                 size: 12, weight: .regular, color: cgba(1, 1, 1, 0.42), anchor: .center)

        // 骑行时长 + 本次里程（表心下方，字号放大便于远看）
        let minutes = Int(t.rideSeconds) / 60
        let seconds = Int(t.rideSeconds) % 60
        drawText(ctx, String(format: "骑行 %d:%02d", minutes, seconds),
                 at: CGPoint(x: center.x, y: center.y + 34),
                 size: 17, weight: .semibold, color: cgba(1, 1, 1, 0.90), anchor: .center)
        drawText(ctx, String(format: "%.1f km", t.odo),
                 at: CGPoint(x: center.x, y: center.y + 58),
                 size: 16, weight: .semibold, color: cgba(0.20, 0.92, 0.86, 1), anchor: .center)

        // 限速牌 / 档位
        let sign = CGPoint(x: center.x + radius * 0.62, y: center.y - radius * 0.58)
        ctx.setFillColor(cgba(1, 1, 1, 0.94))
        ctx.fillEllipse(in: flip(CGRect(x: sign.x - 17, y: sign.y - 17, width: 34, height: 34)))
        ctx.setStrokeColor(cgba(0.88, 0.20, 0.22, 1))
        ctx.setLineWidth(3.2)
        ctx.strokeEllipse(in: flip(CGRect(x: sign.x - 13.5, y: sign.y - 13.5, width: 27, height: 27)))
        drawText(ctx, "\(t.speedLimit)", at: sign, size: 13, weight: .heavy,
                 color: cgba(0, 0, 0, 1), anchor: .center)

        drawText(ctx, t.gear, at: CGPoint(x: center.x - radius * 0.58, y: center.y + radius * 0.60),
                 size: 20, weight: .heavy, color: cgba(0.20, 0.92, 0.86, 1), anchor: .center)

        // 紫色粒子：静止漂浮，加速时向速度数字汇聚
        drawParticles(ctx, center: center, radius: radius, boost: t.boost,
                      speed: t.speed, phase: t.boostPhase)

        // 猛烈加速时的紫色光效
        if t.boost > 0.01 {
            drawBoostGlow(ctx, center: center, radius: radius, boost: t.boost, phase: t.boostPhase)
            drawSpeedNumberGlow(ctx, center: center, boost: t.boost, phase: t.boostPhase)
        }
    }

    /// 确定性伪随机，保证同一粒子每帧身份稳定。
    private static func noise(_ index: Int, _ salt: Double) -> Double {
        let seed = Double(index) * 12.9898 + salt * 78.233
        return abs(sin(seed) * 43758.5453).truncatingRemainder(dividingBy: 1)
    }

    /// 紫色粒子层：
    /// - 静止（boost≈0）：绕表心缓慢漂浮、呼吸明灭
    /// - 加速：向表心（速度数字）汇聚，速度越快收得越快越亮
    /// 两种形态按 boost 线性混合，切换不会跳变。
    private static func drawParticles(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                      boost: Double, speed: Double, phase: Double) {
        let b = min(max(boost, 0), 1)
        let mix = min(1.0, b * 2.6)          // 汇聚权重
        // 汇聚速率随 boost 与车速提升：越快越猛
        let gatherRate = 0.10 + b * 0.55 + min(1.0, speed / 90.0) * 0.35
        let count = 56

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        for i in 0..<count {
            let r1 = noise(i, 1), r2 = noise(i, 2), r3 = noise(i, 3), r4 = noise(i, 4)
            let angle = r1 * Double.pi * 2

            // —— 静止漂浮
            let idleRadius = radius * (0.28 + 0.62 * r2)
            let bob = sin(phase * (0.45 + r3 * 0.75) + r4 * 6.28) * 9
            let idleX = center.x + CGFloat(cos(angle) * (idleRadius + bob))
            let idleY = center.y + CGFloat(sin(angle) * (idleRadius + bob) * 0.92)
            let idleAlpha = 0.30 + 0.34 * (0.5 + 0.5 * sin(phase * 1.15 + r1 * 6.28))

            // —— 向中心汇聚
            let progress = (phase * gatherRate * (0.7 + r2 * 0.6) + r3).truncatingRemainder(dividingBy: 1)
            let startRadius = radius * (0.86 + r4 * 0.26)
            let gatherRadius = CGFloat(startRadius * (1 - progress * 0.93))
            let gatherX = center.x + CGFloat(cos(angle) * Double(gatherRadius))
            let gatherY = center.y + CGFloat(sin(angle) * Double(gatherRadius)) * 0.94
            let gatherAlpha = progress * 0.95 * (0.45 + 0.55 * b)

            let mixC = CGFloat(mix)
            let x = idleX + (gatherX - idleX) * mixC
            let y = idleY + (gatherY - idleY) * mixC
            let alpha = idleAlpha * (1 - mix) + gatherAlpha * mix
            guard alpha > 0.02 else { continue }

            let baseSize = CGFloat(1.5 + r2 * 2.4)
            let size = baseSize * (1 + CGFloat(mix) * CGFloat(progress) * 0.55)

            // 汇聚时补一段径向拖尾，强化“被吸进去”的速度感
            if mix > 0.15 {
                let tailLength = CGFloat(6 + r4 * 10) * CGFloat(mix) * CGFloat(0.4 + progress)
                let tx = x + CGFloat(cos(angle)) * tailLength
                let ty = y + CGFloat(sin(angle)) * tailLength
                ctx.setStrokeColor(cgba(0.72, 0.45, 1.0, alpha * 0.35))
                ctx.setLineWidth(max(1, size * 0.7))
                ctx.setLineCap(.round)
                ctx.move(to: CGPoint(x: x, y: y))
                ctx.addLine(to: CGPoint(x: tx, y: ty))
                ctx.strokePath()
            }

            // 柔光晕：让粒子看起来是发光的而不是实心点
            let halo = size * 3.4
            ctx.setFillColor(cgba(0.62, 0.34, 1.0, alpha * 0.22))
            ctx.fillEllipse(in: flip(CGRect(x: x - halo / 2, y: y - halo / 2, width: halo, height: halo)))

            ctx.setFillColor(cgba(0.86, 0.68, 1.0, alpha))
            ctx.fillEllipse(in: flip(CGRect(x: x - size / 2, y: y - size / 2, width: size, height: size)))
        }
        ctx.restoreGState()
    }

    /// 速度数字背后的紫色光晕，随 boost 脉冲。
    private static func drawSpeedNumberGlow(_ ctx: CGContext, center: CGPoint,
                                            boost: Double, phase: Double) {
        let b = min(max(boost, 0), 1)
        let pulse = 0.7 + 0.3 * sin(phase * 9.5)
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        let colors = [cgba(boostPurple.r, boostPurple.g, boostPurple.b, 0.34 * b * pulse),
                      cgba(boostPurple.r, boostPurple.g, boostPurple.b, 0)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(g,
                                   startCenter: flipPoint(CGPoint(x: center.x, y: center.y - 20)),
                                   startRadius: 6,
                                   endCenter: flipPoint(CGPoint(x: center.x, y: center.y - 20)),
                                   endRadius: 150, options: [])
        }
        ctx.restoreGState()
    }

    /// 全屏边缘的紫色氙气警报：四条边向内扩散的紫光，加速越猛闪得越急越亮。
    static func drawEdgeAlert(_ ctx: CGContext, boost: Double, phase: Double,
                              width: CGFloat = 848, height: CGFloat = 480) {
        let b = min(max(boost, 0), 1)
        guard b > 0.03 else { return }
        // 两段不同频率叠加，形成“警报”那种不规则急闪
        let pulse = 0.45 + 0.55 * (0.6 * abs(sin(phase * 7.2)) + 0.4 * abs(sin(phase * 12.7 + 1.1)))
        let strength = b * pulse
        let depth: CGFloat = 120

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        let edgeColor = cgba(0.58, 0.24, 1.0, 0.50 * strength)
        let clear = cgba(0.58, 0.24, 1.0, 0)

        // 上 / 下
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [edgeColor, clear] as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: flipPoint(CGPoint(x: 0, y: 0)),
                                   end: flipPoint(CGPoint(x: 0, y: depth)), options: [])
            ctx.drawLinearGradient(g, start: flipPoint(CGPoint(x: 0, y: height)),
                                   end: flipPoint(CGPoint(x: 0, y: height - depth)), options: [])
            ctx.drawLinearGradient(g, start: flipPoint(CGPoint(x: 0, y: 0)),
                                   end: flipPoint(CGPoint(x: depth, y: 0)), options: [])
            ctx.drawLinearGradient(g, start: flipPoint(CGPoint(x: width, y: 0)),
                                   end: flipPoint(CGPoint(x: width - depth, y: 0)), options: [])
        }

        // 内侧细描边，脉冲时像氙气灯管
        ctx.setStrokeColor(cgba(0.70, 0.45, 1.0, 0.55 * strength))
        ctx.setLineWidth(2.4)
        ctx.stroke(flip(CGRect(x: 1.2, y: 1.2, width: width - 2.4, height: height - 2.4)))
        ctx.restoreGState()
    }

    /// 加速时表盘外圈的紫色光环脉冲。
    private static func drawBoostGlow(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                      boost: Double, phase: Double) {
        let b = min(max(boost, 0), 1)
        let pulse = 0.72 + 0.28 * sin(phase * 11)

        for layer in 0..<5 {
            let expand = CGFloat(layer) * 5
            let alpha = b * pulse * (0.30 - Double(layer) * 0.052)
            if alpha <= 0 { continue }
            ctx.setStrokeColor(cgba(boostPurple.r, boostPurple.g, boostPurple.b, alpha))
            ctx.setLineWidth(6 - CGFloat(layer) * 0.9)
            ctx.strokeEllipse(in: flip(CGRect(x: center.x - radius - 6 - expand,
                                              y: center.y - radius - 6 - expand,
                                              width: (radius + 6 + expand) * 2,
                                              height: (radius + 6 + expand) * 2)))
        }

        ctx.saveGState()
        let glowColors = [cgba(boostPurple.r, boostPurple.g, boostPurple.b, 0.20 * b * pulse),
                          cgba(boostPurple.r, boostPurple.g, boostPurple.b, 0)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1]) {
            ctx.drawRadialGradient(g,
                                   startCenter: flipPoint(center), startRadius: radius * 0.45,
                                   endCenter: flipPoint(center), endRadius: radius * 1.05, options: [])
        }
        ctx.restoreGState()
    }

    // MARK: - 顶部左右角

    private static func drawTopCorners(_ ctx: CGContext, t: DashboardTelemetry) {
        drawText(ctx, t.clock.isEmpty ? "--:--" : t.clock,
                 at: CGPoint(x: 20, y: 10),
                 size: 26, weight: .bold, color: cgba(1, 1, 1, 0.95), anchor: .left)
        if t.totalOdo > 0 {
            drawText(ctx, String(format: "总 %.1f km", t.totalOdo),
                     at: CGPoint(x: 20, y: 42),
                     size: 11, weight: .medium, color: cgba(1, 1, 1, 0.55), anchor: .left)
        } else {
            drawText(ctx, String(format: "%.1fkm", t.odo),
                     at: CGPoint(x: 20, y: 42),
                     size: 10, weight: .medium, color: cgba(1, 1, 1, 0.4), anchor: .left)
        }
        if !t.gpsStatus.isEmpty {
            let gpsColor = t.gpsStatus.contains("无信号") || t.gpsStatus.contains("未授权") || t.gpsStatus.contains("不可用")
                ? cgba(1.0, 0.62, 0.24, 0.9) : cgba(0.24, 0.88, 0.54, 0.9)
            drawText(ctx, t.gpsStatus, at: CGPoint(x: 20, y: 56),
                     size: 10, weight: .medium, color: gpsColor, anchor: .left)
        }

        let socText = t.hasBMS ? "\(Int(min(max(t.soc, 0), 100)))%" : "--%"
        drawText(ctx, socText, at: CGPoint(x: 828, y: 10),
                 size: 22, weight: .bold,
                 color: t.hasBMS ? cgba(0.24, 0.88, 0.54, 1) : cgba(1, 1, 1, 0.35), anchor: .right)
        drawText(ctx, t.hasBMS ? "电量" : "未连接",
                 at: CGPoint(x: 828, y: 42),
                 size: 9, weight: .regular,
                 color: cgba(1, 1, 1, 0.35), anchor: .right)
    }

    // MARK: - 顶部音乐条

    private static func drawMusicBar(_ ctx: CGContext, t: DashboardTelemetry) {
        let bar = musicBar
        fillPanel(ctx, bar, radius: 14)

        // 音符方块
        let art = CGRect(x: bar.minX + 8, y: bar.minY + 8, width: 28, height: 28)
        let colors = [cgba(0.32, 0.28, 0.72, 1), cgba(0.78, 0.32, 0.52, 1)] as CFArray
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: flip(art), cornerWidth: 8, cornerHeight: 8, transform: nil))
        ctx.clip()
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: flipPoint(CGPoint(x: art.minX, y: art.minY)),
                                   end: flipPoint(CGPoint(x: art.maxX, y: art.maxY)), options: [])
        }
        ctx.restoreGState()
        drawText(ctx, "♪", at: CGPoint(x: art.midX, y: art.midY - 8),
                 size: 15, weight: .bold, color: cgba(1, 1, 1, 0.92), anchor: .center)

        drawText(ctx, "未在播放", at: CGPoint(x: art.maxX + 10, y: bar.minY + 7),
                 size: 13, weight: .semibold, color: cgba(1, 1, 1, 0.88), anchor: .left)
        drawText(ctx, "打开音乐 App 后显示", at: CGPoint(x: art.maxX + 10, y: bar.minY + 25),
                 size: 9, weight: .regular, color: cgba(1, 1, 1, 0.32), anchor: .left)

        // 右侧进度
        let track = CGRect(x: bar.maxX - 96, y: bar.midY - 1.5, width: 64, height: 3)
        ctx.setFillColor(cgba(1, 1, 1, 0.12))
        ctx.fill(flip(track))
        drawText(ctx, "0:00", at: CGPoint(x: bar.maxX - 20, y: bar.midY - 5),
                 size: 9, weight: .regular, color: cgba(1, 1, 1, 0.35), anchor: .right)
    }

    // MARK: - 工具

    private static func fillPanel(_ ctx: CGContext, _ rect: CGRect, radius: CGFloat) {
        ctx.setFillColor(cgba(0.075, 0.088, 0.115, 1))
        ctx.addPath(CGPath(roundedRect: flip(rect), cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.fillPath()
        ctx.setStrokeColor(cgba(1, 1, 1, 0.06))
        ctx.setLineWidth(1)
        ctx.addPath(CGPath(roundedRect: flip(rect), cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.strokePath()
    }

    private static func flip(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: designHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private static func flipPoint(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: designHeight - p.y)
    }

    private static func cgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat) -> CGColor {
        CGColor(red: r, green: g, blue: b, alpha: a)
    }

    private enum TextAnchor { case left, center, right }

    private static func drawText(_ ctx: CGContext, _ string: String, at point: CGPoint,
                                 size: CGFloat, weight: FontWeight, color: CGColor, anchor: TextAnchor) {
        let name: String
        switch weight {
        case .bold: name = "PingFangSC-Semibold"
        case .heavy: name = "PingFangSC-Semibold"
        case .semibold: name = "PingFangSC-Medium"
        case .medium: name = "PingFangSC-Regular"
        case .regular: name = "PingFangSC-Regular"
        }
        var font = CTFontCreateWithName(name as CFString, size, nil)
        if CTFontGetGlyphCount(font) == 0 {
            font = CTFontCreateWithName("HelveticaNeue" as CFString, size, nil)
        }
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
        let w = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        let dx: CGFloat
        switch anchor {
        case .left: dx = 0
        case .center: dx = -w / 2
        case .right: dx = -w
        }
        ctx.saveGState()
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: point.x + dx, y: designHeight - point.y - CTFontGetAscent(font))
        CTLineDraw(line, ctx)
        ctx.restoreGState()
    }

    private enum FontWeight { case regular, medium, semibold, bold, heavy }
}
