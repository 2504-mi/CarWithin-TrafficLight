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
    /// 加速上升沿的脉冲（1 → 0 衰减），只用来放一次扫光，不循环。
    var boostImpulse: Double = 0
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

    private static let boostPurple = (r: 0.694, g: 0.294, b: 1.0)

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

        // 4) 用高斯模糊蒙版挖出羽化窗口
        guard let base = context.makeImage() else { return nil }
        return windowMasked(base, pixelSize: CGSize(width: width, height: height))
    }

    // MARK: - 镂空窗口

    private static let ciContext = CIContext(options: [.cacheIntermediates: false])

    /// 生成高斯羽化蒙版并应用到罩上：窗口内透明，边缘平滑过渡。
    /// 车速表与顶部音乐条要在模糊之后再补白，否则会被窗口边缘的模糊扩散削弱。
    /// 蒙版只由窗口尺寸决定，缓存起来，省掉每帧的模糊运算。
    private static var cachedMask: CIImage?
    private static var cachedMaskSize: CGSize = .zero

    private static func windowMasked(_ image: CGImage, pixelSize: CGSize) -> CGImage? {
        let w = Int(pixelSize.width)
        let h = Int(pixelSize.height)
        guard w > 0, h > 0 else { return image }

        let extent = CGRect(x: 0, y: 0, width: pixelSize.width, height: pixelSize.height)
        let combinedMask: CIImage
        if cachedMaskSize == pixelSize, let mask = cachedMask {
            combinedMask = mask
        } else {
            guard let maskCtx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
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

            // 保护层：透明底 + 白色车速表圆 + 白色音乐条（模糊之后叠加，保证不被削）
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

            // clampedToExtent 防止模糊在画面边界按透明取样，否则整屏四周会多出一圈羽化
            let blurred = CIImage(cgImage: maskCG)
                .clampedToExtent()
                .applyingGaussianBlur(sigma: feather * s * 0.55)
                .cropped(to: extent)
            combinedMask = protectCI.composited(over: blurred).cropped(to: extent)
            cachedMask = combinedMask
            cachedMaskSize = pixelSize
        }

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
        ctx.setStrokeColor(cgba(1, 1, 1, 0.07))
        ctx.setLineWidth(1)
        ctx.strokeEllipse(in: flip(CGRect(x: center.x - radius - 12, y: center.y - radius - 12,
                                          width: (radius + 12) * 2, height: (radius + 12) * 2)))

        let value = CGFloat(min(max(t.speed, 0), 180) / 180)
        let arcRadius = radius - 16
        let boost = CGFloat(min(max(t.boost, 0), 1))

        // 速度弧底
        ctx.setLineCap(.round)
        ctx.setLineWidth(8 + 3 * boost)
        ctx.setStrokeColor(cgba(1, 1, 1, 0.07))
        ctx.addPath(arcPath(center: center, radius: arcRadius, from: dialAngle(0), to: dialAngle(1)))
        ctx.strokePath()

        // 速度弧进度：青 → 蓝，加速时尾端偏品红
        if value > 0.004 {
            ctx.saveGState()
            let tail = boostTint(t.boost, alpha: 1)
            let colors = [cgba(0.20, 0.92, 0.86, 1), cgba(0.16, 0.55, 0.95, 1), tail] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors,
                                  locations: [0, 0.55, 1]) {
                ctx.addPath(arcPath(center: center, radius: arcRadius,
                                    from: dialAngle(0), to: dialAngle(value)))
                ctx.replacePathWithStrokedPath()
                ctx.clip()
                ctx.drawLinearGradient(g,
                                       start: flipPoint(CGPoint(x: center.x - radius, y: center.y + radius)),
                                       end: flipPoint(CGPoint(x: center.x + radius, y: center.y - radius)),
                                       options: [])
            }
            ctx.restoreGState()
        }

        // 加速时的彗尾：叠在弧的末端，越靠近头部越亮越粗，尾巴本身就在表达「还在加速」
        if boost > 0.02, value > 0.01 {
            drawArcComet(ctx, center: center, radius: arcRadius, value: value, boost: boost)
        }

        // 弧末端的光头 + 上升沿的一次扫光
        if value > 0.008 {
            drawArcHead(ctx, center: center, radius: arcRadius, value: value, boost: boost)
        }
        if t.boostImpulse > 0.02, value > 0.02 {
            drawArcSweep(ctx, center: center, radius: arcRadius, value: value,
                         impulse: CGFloat(min(1, t.boostImpulse)))
        }

        // 刻度：0–180，每 10 一格，每 20 一主刻度带数字
        for i in 0...18 {
            let angle = dialAngle(CGFloat(i) / 18)
            let major = i % 2 == 0
            let outer = radius - 26
            let inner = outer - (major ? 13 : 6)
            ctx.setLineWidth(major ? 1.8 : 1)
            ctx.setStrokeColor(cgba(1, 1, 1, major ? 0.50 : 0.16))
            ctx.move(to: flipPoint(CGPoint(x: center.x + cos(angle) * inner, y: center.y + sin(angle) * inner)))
            ctx.addLine(to: flipPoint(CGPoint(x: center.x + cos(angle) * outer, y: center.y + sin(angle) * outer)))
            ctx.strokePath()

            if major {
                let r = outer - 24
                drawText(ctx, "\(i * 10)",
                         at: CGPoint(x: center.x + cos(angle) * r, y: center.y + sin(angle) * r),
                         size: 11.5, weight: .medium, color: cgba(1, 1, 1, 0.48), anchor: .center)
            }
        }

        // 指针：细长三角，纯白。保留最近几帧位置做残影，让指针「扫过」而不是「跳过去」。
        let angle = dialAngle(value)
        if let last = needleTrail.last, abs(angle - last) > 0.7 { needleTrail.removeAll() }
        needleTrail.append(angle)
        if needleTrail.count > 4 { needleTrail.removeFirst(needleTrail.count - 4) }
        let trailAlphas: [CGFloat] = [0, 0.14, 0.075, 0.035]
        // 指针几乎不动时不画残影，避免静止时白针发虚发胖
        let spread = (needleTrail.max() ?? 0) - (needleTrail.min() ?? 0)
        if needleTrail.count > 1, spread > 0.004 {
            for i in 0..<(needleTrail.count - 1) {
                let age = needleTrail.count - 1 - i
                drawNeedle(ctx, center: center, radius: radius, angle: needleTrail[i],
                           alpha: trailAlphas[min(age, 3)], widthScale: 0.85)
            }
        }
        drawNeedle(ctx, center: center, radius: radius, angle: angle, alpha: 0.92, widthScale: 1)
        ctx.setFillColor(cgba(1, 1, 1, 0.96))
        ctx.fillEllipse(in: flip(CGRect(x: center.x - 4, y: center.y - 4, width: 8, height: 8)))

        // 中心读数：机械滚轮式，速度连续变化时数字平滑滚动而不是整数跳变
        // 加速时数字极轻微偏品红（4%），是状态提示而不是特效
        drawOdometerSpeed(ctx, value: t.speed,
                          at: CGPoint(x: center.x, y: center.y - 52),
                          size: 62,
                          color: cgba(1 - 0.05 * boost, 1 - 0.09 * boost, 1, 1))
        drawText(ctx, "km/h", at: CGPoint(x: center.x, y: center.y + 13),
                 size: 11, weight: .regular, color: cgba(1, 1, 1, 0.40), anchor: .center)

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

        // 极淡的紫色星尘：静止时缓慢漂移，加速时微微内收、变亮（不做爆发式粒子）
        drawDust(ctx, center: center, radius: radius, boost: t.boost, phase: t.boostPhase)

        // 加速时数字背后补一圈极淡光晕（能量集中在速度弧上，这里只做衬托）
        if t.boost > 0.02 {
            drawSpeedHalo(ctx, center: center, boost: t.boost, phase: t.boostPhase)
        }
    }

    /// 表盘角度：视觉坐标系（y 向下），左下 135° → 正上 270° → 右下 405°。
    /// 刻度、数字、指针、弧线全部用这一个函数，避免出现上下镜像。
    private static func dialAngle(_ fraction: CGFloat) -> CGFloat {
        .pi * 0.75 + .pi * 1.5 * fraction
    }

    /// 最近几帧的指针角度（用于残影）。
    private static var needleTrail: [CGFloat] = []

    private static func drawNeedle(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                   angle: CGFloat, alpha: CGFloat, widthScale: CGFloat) {
        let tip = CGPoint(x: center.x + cos(angle) * (radius - 34),
                          y: center.y + sin(angle) * (radius - 34))
        let back = CGPoint(x: center.x - cos(angle) * 9,
                           y: center.y - sin(angle) * 9)
        let nx = cos(angle + .pi / 2) * 5.5 * widthScale
        let ny = sin(angle + .pi / 2) * 5.5 * widthScale
        ctx.setFillColor(cgba(1, 1, 1, alpha))
        ctx.beginPath()
        ctx.move(to: flipPoint(tip))
        ctx.addLine(to: flipPoint(CGPoint(x: back.x + nx, y: back.y + ny)))
        ctx.addLine(to: flipPoint(CGPoint(x: back.x - nx, y: back.y - ny)))
        ctx.closePath()
        ctx.fillPath()
    }

    /// 用采样点画弧：每个点都走 flipPoint，和刻度/指针共用同一套坐标。
    private static func arcPath(center: CGPoint, radius: CGFloat,
                                from: CGFloat, to: CGFloat) -> CGPath {
        let path = CGMutablePath()
        let steps = max(2, Int(abs(to - from) / 0.03))
        for i in 0...steps {
            let a = from + (to - from) * CGFloat(i) / CGFloat(steps)
            let point = flipPoint(CGPoint(x: center.x + cos(a) * radius,
                                          y: center.y + sin(a) * radius))
            if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    /// 加速色：boost 为 0 时保持蓝色，越高越偏紫。
    private static func boostTint(_ boost: Double, alpha: CGFloat = 1) -> CGColor {
        let b = CGFloat(min(max(boost, 0), 1))
        let r = 0.16 + (CGFloat(boostPurple.r) - 0.16) * b
        let g = 0.55 + (CGFloat(boostPurple.g) - 0.55) * b
        let bl = 0.95 + (CGFloat(boostPurple.b) - 0.95) * b
        return cgba(r, g, bl, alpha)
    }

    /// 确定性伪随机，保证同一颗星尘每帧身份稳定。
    private static func noise(_ index: Int, _ salt: Double) -> Double {
        let seed = Double(index) * 12.9898 + salt * 78.233
        return abs(sin(seed) * 43758.5453).truncatingRemainder(dividingBy: 1)
    }

    /// 表盘里的星尘：16 颗极小光点，十几秒才漂移一个来回，缓慢明灭。
    /// 加速时不迸发，只轻微内收并提亮，保持画面安静。
    private static func drawDust(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                 boost: Double, phase: Double) {
        let b = min(max(boost, 0), 1)
        let count = 16

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        for i in 0..<count {
            let r1 = noise(i, 1), r2 = noise(i, 2), r3 = noise(i, 3)
            let angle = r1 * Double.pi * 2
            let drift = sin(phase * 0.16 + r3 * 6.28) * 4.0
            let baseR = radius * (0.30 + 0.60 * r2)
            let rr = (baseR + drift) * (1 - 0.22 * b)
            let x = center.x + CGFloat(cos(angle) * rr)
            let y = center.y + CGFloat(sin(angle) * rr) * 0.94
            let twinkle = 0.5 + 0.5 * sin(phase * 0.55 + r1 * 6.28)
            let alpha = (0.10 + 0.12 * twinkle) + 0.22 * b
            let size = CGFloat(1.0 + r2 * 1.4) * (1 + 0.5 * CGFloat(b))

            ctx.setFillColor(cgba(0.80, 0.72, 1.0, CGFloat(alpha)))
            ctx.fillEllipse(in: flip(CGRect(x: x - size / 2, y: y - size / 2,
                                            width: size, height: size)))
        }
        ctx.restoreGState()
    }

    /// 加速彗尾：沿速度弧从当前进度往回衰减约 45°，越往尾越细越暗。
    /// 尾巴本身就是「加速度」的读数，不需要额外画圈。
    private static func drawArcComet(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                     value: CGFloat, boost: CGFloat) {
        let start = dialAngle(0)
        let head = dialAngle(value)
        let span: CGFloat = 0.62          // 尾长（弧度，约 35°）
        let segments = 9

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setLineCap(.round)
        for i in 0..<segments {
            let k = CGFloat(i) / CGFloat(segments - 1)      // 0 头部 → 1 尾梢
            let from = max(start, head - span * (k + 0.10))
            let to = max(start + 0.001, head - span * k)
            guard to > from else { continue }
            let fade = (1 - k) * (1 - k)
            ctx.setStrokeColor(cgba(0.86, 0.66, 1.0, 0.40 * boost * fade))
            ctx.setLineWidth((10 + 4 * boost) * (1 - k * 0.78))
            ctx.addPath(arcPath(center: center, radius: radius, from: from, to: to))
            ctx.strokePath()
        }
        ctx.restoreGState()
    }

    /// 速度弧末端的小光头：一个实心点 + 一圈径向柔光，让弧「有端点」。
    private static func drawArcHead(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                    value: CGFloat, boost: CGFloat) {
        let a = dialAngle(value)
        let p = CGPoint(x: center.x + cos(a) * radius, y: center.y + sin(a) * radius)
        let core = CGFloat(2.0 + 1.6 * boost)

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        let glow = 10 + 14 * boost
        let colors = [cgba(0.80, 0.55, 1.0, 0.30 + 0.30 * boost),
                      cgba(0.65, 0.35, 1.0, 0)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(g, startCenter: flipPoint(p), startRadius: 0,
                                   endCenter: flipPoint(p), endRadius: glow, options: [])
        }
        ctx.setFillColor(cgba(1, 1, 1, 0.85 + 0.15 * boost))
        ctx.fillEllipse(in: flip(CGRect(x: p.x - core, y: p.y - core,
                                        width: core * 2, height: core * 2)))
        ctx.restoreGState()
    }

    /// 上升沿扫光：加速刚开始的一瞬间，一道亮弧从起点冲到当前进度后消散。
    /// 只放一次，不循环，所以不会变成「一直在闪」。
    private static func drawArcSweep(_ ctx: CGContext, center: CGPoint, radius: CGFloat,
                                     value: CGFloat, impulse: CGFloat) {
        let progress = pow(1 - impulse, 0.55)        // 前期快、后期收
        let head = max(0, min(value, value * progress))
        let span: CGFloat = 0.16
        let from = max(dialAngle(0), dialAngle(head - span))
        let to = dialAngle(head)
        guard to > from else { return }
        let alpha = impulse * impulse * 0.62

        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        ctx.setLineCap(.round)
        ctx.setStrokeColor(cgba(0.86, 0.66, 1.0, alpha))
        ctx.setLineWidth(13)
        ctx.addPath(arcPath(center: center, radius: radius, from: from, to: to))
        ctx.strokePath()
        ctx.setStrokeColor(cgba(1, 1, 1, alpha * 0.85))
        ctx.setLineWidth(4)
        ctx.addPath(arcPath(center: center, radius: radius, from: from, to: to))
        ctx.strokePath()
        ctx.restoreGState()
    }

    /// 速度数字背后极淡的紫色光晕，慢呼吸。
    private static func drawSpeedHalo(_ ctx: CGContext, center: CGPoint,
                                      boost: Double, phase: Double) {
        let b = CGFloat(min(max(boost, 0), 1))
        let breath = 0.9 + 0.1 * CGFloat(sin(phase * 1.2))
        ctx.saveGState()
        ctx.setBlendMode(.plusLighter)
        let colors = [cgba(CGFloat(boostPurple.r), CGFloat(boostPurple.g),
                           CGFloat(boostPurple.b), 0.09 * b * breath),
                      cgba(CGFloat(boostPurple.r), CGFloat(boostPurple.g),
                           CGFloat(boostPurple.b), 0)] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: colors, locations: [0, 1]) {
            ctx.drawRadialGradient(g,
                                   startCenter: flipPoint(CGPoint(x: center.x, y: center.y - 18)),
                                   startRadius: 8,
                                   endCenter: flipPoint(CGPoint(x: center.x, y: center.y - 18)),
                                   endRadius: 88, options: [])
        }
        ctx.restoreGState()
    }

    // MARK: - 速度数字（滚轮）

    /// 仪表数字字体：DIN Alternate，等宽、机械感强；取不到时回退 Helvetica。
    private static func instrumentFont(_ size: CGFloat) -> CTFont {
        var font = CTFontCreateWithName("DINAlternate-Bold" as CFString, size, nil)
        if CTFontGetGlyphCount(font) == 0 {
            font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, size, nil)
        }
        return font
    }

    private static func measure(_ string: String, font: CTFont) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: string, attributes: attrs))
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// 机械滚轮式速度：数值连续变化时每一位平滑滚动，而不是整数跳变。
    /// 每位数码被裁在自己的单元格里，上下两颗数字按小数部分错位，滚过即进位。
    private static func drawOdometerSpeed(_ ctx: CGContext, value: Double,
                                          at point: CGPoint, size: CGFloat, color: CGColor) {
        let font = instrumentFont(size)
        let cellW = measure("0", font: font)
        let cellH = size * 1.14
        let v = min(max(value.isFinite ? value : 0, 0), 999)
        let digits = max(1, String(Int(v)).count)
        var left = point.x - cellW * CGFloat(digits) / 2

        ctx.saveGState()
        for k in stride(from: digits - 1, through: 0, by: -1) {
            let place = pow(10.0, Double(k))
            let raw = (v / place).truncatingRemainder(dividingBy: 10)
            let base = Int(floor(raw))
            let frac = CGFloat(raw - Double(base))
            let cell = CGRect(x: left, y: point.y - 2, width: cellW, height: cellH)

            ctx.saveGState()
            ctx.clip(to: flip(cell))
            drawDigit(ctx, base % 10, centerX: cell.midX, topY: cell.minY - frac * cellH,
                      font: font, color: color)
            if frac > 0.002 {
                drawDigit(ctx, (base + 1) % 10, centerX: cell.midX,
                          topY: cell.minY + (1 - frac) * cellH, font: font, color: color)
            }
            ctx.restoreGState()
            left += cellW
        }
        ctx.restoreGState()
    }

    private static func drawDigit(_ ctx: CGContext, _ digit: Int, centerX: CGFloat, topY: CGFloat,
                                  font: CTFont, color: CGColor) {
        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color
        ]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: "\(digit)", attributes: attrs))
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: centerX - width / 2,
                                   y: designHeight - topY - CTFontGetAscent(font))
        CTLineDraw(line, ctx)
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
