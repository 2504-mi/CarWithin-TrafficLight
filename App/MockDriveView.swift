import UIKit

/// 模拟演示：不连接车辆/仪表，本地合成「CarPlay 地图 + 仪表叠加层」的画面，
/// 效果与真实投屏一致（真机上地图来自 CarPlay，这里用示意路网代替）。
final class MockDriveView: UIView {
    var onClose: (() -> Void)?

    private let designSize = CGSize(width: 848, height: 480)
    private var displayLink: CADisplayLink?
    private var lastTick: CFTimeInterval = 0
    private var lastOverlayRefresh: CFTimeInterval = 0
    private var elapsed: Double = 0
    private var speed: Double = 28
    private var targetSpeed: Double = 28
    private var odometer: Double = 0
    private var showBMS = false
    private var mockBoost: Double = 0
    private var mockBoostPhase: Double = 0
    private var lastMockSpeed: Double = -1

    // 红绿灯模拟
    private var lightPhase = 0
    private var lightCountdown: Double = 30
    private var lightDistance: Double = 180
    private let phases: [(name: String, color: UIColor, duration: Double)] = [
        ("红灯", UIColor(red: 1.00, green: 0.30, blue: 0.36, alpha: 1), 30),
        ("绿灯", UIColor(red: 0.24, green: 0.88, blue: 0.54, alpha: 1), 24),
        ("黄灯", UIColor(red: 1.00, green: 0.77, blue: 0.24, alpha: 1), 3)
    ]

    private let closeButton = UIButton(type: .system)
    private let rotateButton = UIButton(type: .system)
    private let hintLabel = UILabel()
    private var cachedOverlay: CGImage?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = UIColor(red: 0.03, green: 0.05, blue: 0.07, alpha: 1)
        isOpaque = true
        contentMode = .redraw

        closeButton.setImage(UIImage(systemName: "xmark.circle.fill"), for: .normal)
        closeButton.tintColor = .white.withAlphaComponent(0.8)
        closeButton.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)
        closeButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(closeButton)

        rotateButton.setImage(UIImage(systemName: "arrow.triangle.2.circlepath"), for: .normal)
        rotateButton.tintColor = .white.withAlphaComponent(0.8)
        rotateButton.addTarget(self, action: #selector(rotateTapped), for: .touchUpInside)
        rotateButton.translatesAutoresizingMaskIntoConstraints = false
        addSubview(rotateButton)

        hintLabel.font = .systemFont(ofSize: 11, weight: .medium)
        hintLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        hintLabel.textAlignment = .center
        hintLabel.numberOfLines = 2
        hintLabel.text = "模拟演示 · 未连接车辆与仪表\n中间镂空处是真机上 CarPlay 地图的位置"
        hintLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hintLabel)

        NSLayoutConstraint.activate([
            closeButton.topAnchor.constraint(equalTo: safeAreaLayoutGuide.topAnchor, constant: 8),
            closeButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -14),
            closeButton.widthAnchor.constraint(equalToConstant: 34),
            closeButton.heightAnchor.constraint(equalToConstant: 34),
            rotateButton.centerYAnchor.constraint(equalTo: closeButton.centerYAnchor),
            rotateButton.trailingAnchor.constraint(equalTo: closeButton.leadingAnchor, constant: -14),
            rotateButton.widthAnchor.constraint(equalToConstant: 34),
            rotateButton.heightAnchor.constraint(equalToConstant: 34),
            hintLabel.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -6),
            hintLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            hintLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16)
        ])

        addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(handleTap(_:))))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    deinit { displayLink?.invalidate() }

    func start() {
        guard displayLink == nil else { return }
        let link = CADisplayLink(target: self, selector: #selector(step(_:)))
        link.add(to: .main, forMode: .common)
        displayLink = link
    }

    func stop() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func closeTapped() { stop(); onClose?() }

    @objc private func rotateTapped() {
        guard #available(iOS 16.0, *), let scene = window?.windowScene else { return }
        let isLandscape = scene.interfaceOrientation.isLandscape
        scene.requestGeometryUpdate(.iOS(interfaceOrientations: isLandscape ? .portrait : .landscapeRight))
    }

    @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
        let point = gesture.location(in: self)
        guard let canvas = canvasRect, canvas.contains(point) else { return }
        let localX = (point.x - canvas.minX) / canvas.width * designSize.width
        guard localX > designSize.width * 0.72 else { return }
        showBMS.toggle()
        cachedOverlay = nil
        setNeedsDisplay()
    }

    // MARK: - 推进

    @objc private func step(_ link: CADisplayLink) {
        guard lastTick > 0 else { lastTick = link.timestamp; return }
        let dt = min(link.timestamp - lastTick, 0.25)
        lastTick = link.timestamp
        elapsed += dt

        // 红灯减速 / 绿灯提速
        switch phases[lightPhase].name {
        case "红灯": targetSpeed = lightDistance < 60 ? 0 : min(45, lightDistance * 0.7)
        case "黄灯": targetSpeed = lightDistance < 40 ? 8 : 24
        default: targetSpeed = 38 + sin(elapsed * 0.42) * 8
        }
        speed = targetSpeed < speed ? max(targetSpeed, speed - 24 * dt) : min(targetSpeed, speed + 8 * dt)
        odometer += speed / 3600 * dt

        lightCountdown -= dt
        if lightCountdown <= 0 {
            lightPhase = (lightPhase + 1) % phases.count
            lightCountdown = phases[lightPhase].duration
            lightDistance = 180
        }
        if speed > 1 { lightDistance = max(0, lightDistance - speed / 3.6 * dt) }

        if link.timestamp - lastOverlayRefresh >= 0.1 {
            lastOverlayRefresh = link.timestamp
            refreshOverlay()
            setNeedsDisplay()
        }
    }

    private func refreshOverlay() {
        // 模拟加速 → 氮气动效（绿灯起步时最容易触发）
        if lastMockSpeed >= 0 {
            let accel = (speed - lastMockSpeed) / 0.1
            let target = accel > 2.5 ? min(1, (accel - 2.5) / 6.0) : 0
            mockBoost = target > mockBoost ? mockBoost + (target - mockBoost) * 0.6 : mockBoost * 0.92
            if mockBoost < 0.02 { mockBoost = 0 }
        }
        lastMockSpeed = speed
        mockBoostPhase += 0.1

        var telemetry = DashboardTelemetry()
        telemetry.speed = speed
        telemetry.speedLimit = 25
        telemetry.gear = speed > 1 ? "D" : "P"
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        telemetry.clock = formatter.string(from: Date())
        telemetry.odo = odometer
        telemetry.totalOdo = odometer
        telemetry.rideSeconds = elapsed
        telemetry.tripMinutes = Int(elapsed / 60)
        telemetry.avgSpeed = elapsed > 5 ? odometer / elapsed * 3600 : 0
        telemetry.hasBMS = showBMS
        telemetry.boost = mockBoost
        telemetry.boostPhase = mockBoostPhase
        telemetry.soc = 78
        telemetry.voltage = 76.8
        telemetry.current = 8.4
        telemetry.temperature = 27.5
        telemetry.range = 86
        cachedOverlay = DashboardOverlayRenderer.render(size: designSize, telemetry: telemetry)
    }

    private var canvasRect: CGRect? {
        guard bounds.width > 1, bounds.height > 1 else { return nil }
        let scale = min(bounds.width / designSize.width, bounds.height / designSize.height)
        let size = CGSize(width: designSize.width * scale, height: designSize.height * scale)
        let top = safeAreaInsets.top + 24
        let available = bounds.height - top - safeAreaInsets.bottom - 34
        return CGRect(x: (bounds.width - size.width) / 2,
                      y: top + max(0, (available - size.height) / 2),
                      width: size.width, height: size.height)
    }

    // MARK: - 绘制

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let canvas = canvasRect else { return }
        let scale = canvas.width / designSize.width
        ctx.saveGState()
        ctx.translateBy(x: canvas.minX, y: canvas.minY)
        ctx.scaleBy(x: scale, y: scale)

        // 模拟的 CarPlay 地图底图
        drawMapBackground(ctx)
        // 仪表叠加层（与真实投屏使用同一个渲染器）
        if cachedOverlay == nil { refreshOverlay() }
        if let overlay = cachedOverlay {
            // 用 UIImage 绘制，UIKit 会自动处理坐标系翻转
            UIImage(cgImage: overlay).draw(in: CGRect(origin: .zero, size: designSize))
        }

        ctx.restoreGState()
    }

    /// 示意地图：真机上这一层是 CarPlay 的真实地图，这里尽量画得像暗色导航图。
    private func drawMapBackground(_ ctx: CGContext) {
        let frame = CGRect(origin: .zero, size: designSize)
        ctx.saveGState()
        UIBezierPath(rect: frame).addClip()

        // 底色
        let colors = [UIColor(red: 0.055, green: 0.075, blue: 0.09, alpha: 1).cgColor,
                      UIColor(red: 0.035, green: 0.05, blue: 0.062, alpha: 1).cgColor]
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: 480), options: [])
        }

        // 街区色块（略亮的方块，模拟建筑群）
        ctx.setFillColor(UIColor(red: 0.075, green: 0.095, blue: 0.11, alpha: 1).cgColor)
        let blocks: [CGRect] = [
            CGRect(x: 210, y: 70, width: 92, height: 78), CGRect(x: 320, y: 66, width: 110, height: 60),
            CGRect(x: 452, y: 74, width: 86, height: 84), CGRect(x: 556, y: 68, width: 74, height: 72),
            CGRect(x: 214, y: 176, width: 88, height: 62), CGRect(x: 330, y: 170, width: 96, height: 70),
            CGRect(x: 446, y: 178, width: 78, height: 58), CGRect(x: 552, y: 172, width: 80, height: 66),
            CGRect(x: 218, y: 268, width: 84, height: 70), CGRect(x: 328, y: 264, width: 104, height: 62),
            CGRect(x: 448, y: 270, width: 80, height: 66), CGRect(x: 548, y: 266, width: 84, height: 60),
            CGRect(x: 222, y: 362, width: 90, height: 52), CGRect(x: 336, y: 358, width: 92, height: 56)
        ]
        for r in blocks { ctx.fill(r) }

        // 次干路
        ctx.setStrokeColor(UIColor(red: 0.10, green: 0.13, blue: 0.155, alpha: 1).cgColor)
        ctx.setLineWidth(9)
        for x in [204.0, 316.0, 440.0, 544.0, 644.0] {
            ctx.move(to: CGPoint(x: x, y: 0))
            ctx.addLine(to: CGPoint(x: x - 8, y: 480))
        }
        for y in [160.0, 254.0, 348.0] {
            ctx.move(to: CGPoint(x: 0, y: y))
            ctx.addLine(to: CGPoint(x: 848, y: y - 12))
        }
        ctx.strokePath()

        // 主干道
        ctx.setStrokeColor(UIColor(red: 0.135, green: 0.175, blue: 0.205, alpha: 1).cgColor)
        ctx.setLineWidth(24)
        ctx.move(to: CGPoint(x: 0, y: 254))
        ctx.addLine(to: CGPoint(x: 848, y: 242))
        ctx.strokePath()
        ctx.setLineWidth(20)
        ctx.move(to: CGPoint(x: 440, y: 0))
        ctx.addLine(to: CGPoint(x: 432, y: 480))
        ctx.strokePath()

        // 道路中心虚线
        ctx.setStrokeColor(UIColor(red: 0.28, green: 0.32, blue: 0.34, alpha: 0.55).cgColor)
        ctx.setLineWidth(1.2)
        ctx.setLineDash(phase: 0, lengths: [7, 9])
        ctx.move(to: CGPoint(x: 0, y: 254))
        ctx.addLine(to: CGPoint(x: 848, y: 242))
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.setLineCap(.round)

        // 店铺 / POI
        let pois: [(String, CGPoint)] = [
            ("聚友烧烤", CGPoint(x: 262, y: 112)), ("万佳口腔", CGPoint(x: 372, y: 96)),
            ("张亮麻辣烫", CGPoint(x: 496, y: 118)), ("龙腾大厦", CGPoint(x: 590, y: 104)),
            ("阿玲菜茶", CGPoint(x: 262, y: 208)), ("二环北路", CGPoint(x: 470, y: 210)),
            ("排骨咸饭", CGPoint(x: 352, y: 300)), ("富豪大酒家", CGPoint(x: 580, y: 300)),
            ("彩虹知知", CGPoint(x: 300, y: 396))
        ]
        for (name, p) in pois {
            ctx.setFillColor(UIColor(red: 0.45, green: 0.55, blue: 0.62, alpha: 0.85).cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - 2.5, y: p.y - 2.5, width: 5, height: 5))
            drawText(name, at: CGPoint(x: p.x + 7, y: p.y - 6),
                     font: .systemFont(ofSize: 9, weight: .regular),
                     color: UIColor(red: 0.62, green: 0.70, blue: 0.76, alpha: 0.9), centered: false)
        }

        // 路名
        drawText("二环北路", at: CGPoint(x: 150, y: 236),
                 font: .systemFont(ofSize: 9, weight: .medium),
                 color: UIColor(red: 0.5, green: 0.58, blue: 0.64, alpha: 0.8), centered: true)
        drawText("新华路", at: CGPoint(x: 700, y: 228),
                 font: .systemFont(ofSize: 9, weight: .medium),
                 color: UIColor(red: 0.5, green: 0.58, blue: 0.64, alpha: 0.8), centered: true)

        // 导航路线
        let route = UIBezierPath()
        route.move(to: CGPoint(x: 432, y: 470))
        route.addLine(to: CGPoint(x: 432, y: 300))
        route.addCurve(to: CGPoint(x: 452, y: 96), controlPoint1: CGPoint(x: 388, y: 236), controlPoint2: CGPoint(x: 424, y: 160))
        ctx.setStrokeColor(UIColor(red: 0.20, green: 0.92, blue: 0.86, alpha: 0.22).cgColor)
        ctx.setLineWidth(20); ctx.setLineJoin(.round)
        ctx.addPath(route.cgPath); ctx.strokePath()
        ctx.setStrokeColor(UIColor(red: 0.32, green: 0.95, blue: 0.95, alpha: 1).cgColor)
        ctx.setLineWidth(7)
        ctx.addPath(route.cgPath); ctx.strokePath()

        // 自车
        let car = CGPoint(x: 432, y: 436)
        ctx.setFillColor(UIColor(red: 0.20, green: 0.92, blue: 0.86, alpha: 0.16).cgColor)
        ctx.fillEllipse(in: CGRect(x: car.x - 32, y: car.y - 32, width: 64, height: 64))
        ctx.setFillColor(UIColor.white.cgColor)
        let carPath = UIBezierPath()
        carPath.move(to: CGPoint(x: car.x, y: car.y - 15))
        carPath.addLine(to: CGPoint(x: car.x + 11, y: car.y + 11))
        carPath.addLine(to: CGPoint(x: car.x, y: car.y + 5))
        carPath.addLine(to: CGPoint(x: car.x - 11, y: car.y + 11))
        carPath.close()
        ctx.setShadow(offset: CGSize(width: 0, height: 2), blur: 10, color: UIColor.cyan.cgColor)
        ctx.addPath(carPath.cgPath); ctx.fillPath()
        ctx.setShadow(offset: .zero, blur: 0, color: nil)

        // 顶部导航提示（在镂空窗口内）
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.45).cgColor)
        let navRect = CGRect(x: 236, y: 64, width: 368, height: 52)
        ctx.addPath(UIBezierPath(roundedRect: navRect, cornerRadius: 12).cgPath)
        ctx.fillPath()
        drawText("\(max(0, Int(lightDistance))) m 后直行", at: CGPoint(x: navRect.midX, y: 73),
                 font: .systemFont(ofSize: 15, weight: .semibold), color: .white, centered: true)
        drawText("剩余 6.2 km · 预计 \(arrivalTime()) 到达", at: CGPoint(x: navRect.midX, y: 95),
                 font: .systemFont(ofSize: 9, weight: .regular),
                 color: UIColor.white.withAlphaComponent(0.55), centered: true)

        ctx.restoreGState()
    }

    private func drawTrafficCard(_ ctx: CGContext) {
        let phase = phases[lightPhase]
        let card = CGRect(x: 264, y: 396, width: 320, height: 54)
        ctx.saveGState()
        UIBezierPath(roundedRect: card, cornerRadius: 14).addClip()
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.6).cgColor)
        ctx.fill(card)
        ctx.restoreGState()

        ctx.setFillColor(phase.color.withAlphaComponent(0.28).cgColor)
        ctx.fillEllipse(in: CGRect(x: card.minX + 14, y: card.midY - 10, width: 20, height: 20))
        ctx.setFillColor(phase.color.cgColor)
        ctx.fillEllipse(in: CGRect(x: card.minX + 18, y: card.midY - 6, width: 12, height: 12))

        drawText("前方路口 · \(phase.name)", at: CGPoint(x: card.minX + 44, y: card.midY - 10),
                 font: .systemFont(ofSize: 14, weight: .semibold), color: .white, centered: false)
        drawText("距路口 \(max(0, Int(lightDistance))) m", at: CGPoint(x: card.minX + 44, y: card.midY + 6),
                 font: .systemFont(ofSize: 9, weight: .regular),
                 color: UIColor.white.withAlphaComponent(0.55), centered: false)

        drawText("\(Int(ceil(lightCountdown)))", at: CGPoint(x: card.maxX - 42, y: card.midY - 8),
                 font: .monospacedDigitSystemFont(ofSize: 28, weight: .bold), color: phase.color, centered: true)
        drawText("s", at: CGPoint(x: card.maxX - 16, y: card.midY + 6),
                 font: .systemFont(ofSize: 10, weight: .regular),
                 color: UIColor.white.withAlphaComponent(0.5), centered: true)
    }

    private func arrivalTime() -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: Date().addingTimeInterval(6.2 / 28 * 3600))
    }

    private func drawText(_ text: String, at point: CGPoint, font: UIFont, color: UIColor, centered: Bool) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: CGPoint(x: centered ? point.x - size.width / 2 : point.x, y: point.y),
                                withAttributes: attributes)
    }
}
