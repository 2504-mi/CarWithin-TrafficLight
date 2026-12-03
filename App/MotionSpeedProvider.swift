import CoreLocation
import CoreMotion
import Foundation
import UIKit

/// 50 Hz 惯导 + 1 Hz GNSS 速度融合，替代直接读 GPS 的延迟方案。
///
/// 采样与喂入方式移植自 NinebotDash（GPL-3.0，见 App/SpeedFusionEngine.swift 头部），
/// 核心是：CoreMotion 六轴（不含磁力计）在 `.xArbitraryZVertical` 参考系下取水平加速度，
/// 50 Hz 积分出速度，再用 1 Hz 的 GNSS 多普勒速度做 Smith Predictor 修正，
/// 因此指针响应约 100 ms，而不是 GPS 原生的 1–2 秒。
final class MotionSpeedProvider: NSObject, CLLocationManagerDelegate {
    var onStatus: ((String) -> Void)?

    private let lock = NSLock()
    private let locationManager = CLLocationManager()
    private let motionManager = CMMotionManager()
    private let fusion = SpeedFusionEngine()
    private let motionQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "CarWithin.speedFusion"
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInteractive
        return queue
    }()

    private var lastValidLocation: CLLocation?
    private var hasValidFix = false
    private var isMotionRunning = false

    override init() {
        super.init()
        locationManager.delegate = self
        // automotiveNavigation + BestForNavigation 让系统走车载 GNSS 多普勒模式，
        // 剩下的固定滤波延迟由融合引擎的 Smith Predictor 补掉。
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.pausesLocationUpdatesAutomatically = false
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        if modes.contains("location") {
            locationManager.allowsBackgroundLocationUpdates = true
            locationManager.showsBackgroundLocationIndicator = true
        }
    }

    /// 融合后的实时速度（km/h），50 Hz 更新。
    var speedKmh: Double {
        lock.lock(); defer { lock.unlock() }
        return fusion.speedKmh
    }

    var hasFix: Bool {
        lock.lock(); defer { lock.unlock() }
        return hasValidFix
    }

    private var isAuthorized: Bool {
        let status = locationManager.authorizationStatus
        return status == .authorizedWhenInUse || status == .authorizedAlways
    }

    func start() {
        switch locationManager.authorizationStatus {
        case .notDetermined:
            locationManager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            onStatus?("定位未授权")
        default:
            break
        }
        locationManager.startUpdatingLocation()
        startMotion()
        if isAuthorized {
            onStatus?(motionManager.isDeviceMotionAvailable ? "惯导融合已启动" : "纯 GPS（无惯导）")
        }
    }

    func stop() {
        locationManager.stopUpdatingLocation()
        motionManager.stopDeviceMotionUpdates()
        isMotionRunning = false
        lastValidLocation = nil
        lock.lock()
        fusion.reset()
        hasValidFix = false
        lock.unlock()
    }

    private func startMotion() {
        guard !isMotionRunning else { return }
        guard motionManager.isDeviceMotionAvailable else {
            onStatus?("无惯导，纯 GPS")
            return
        }
        isMotionRunning = true
        motionManager.deviceMotionUpdateInterval = 1.0 / 50.0
        motionManager.startDeviceMotionUpdates(using: .xArbitraryZVertical, to: motionQueue) { [weak self] motion, _ in
            guard let self, let motion else { return }
            let uptime = ProcessInfo.processInfo.systemUptime
            let rate = motion.rotationRate
            let rotationMag = (rate.x * rate.x + rate.y * rate.y + rate.z * rate.z).squareRoot()

            // CoreMotion 的 userAcceleration 以 g 为单位，换成 m/s²；符号取反对齐车辆前进方向。
            let axDevice = -motion.userAcceleration.x * 9.80665
            let ayDevice = -motion.userAcceleration.y * 9.80665
            let azDevice = -motion.userAcceleration.z * 9.80665

            // 设备坐标系 → 水平世界平面，用重力向量自校验转置/直乘哪个正确。
            let matrix = motion.attitude.rotationMatrix
            let gravity = motion.gravity
            let gzTranspose = matrix.m13 * gravity.x + matrix.m23 * gravity.y + matrix.m33 * gravity.z
            let gzDirect = matrix.m31 * gravity.x + matrix.m32 * gravity.y + matrix.m33 * gravity.z
            let useTranspose = abs(gzTranspose + 1.0) <= abs(gzDirect + 1.0)

            let worldX: Double
            let worldY: Double
            if useTranspose {
                worldX = matrix.m11 * axDevice + matrix.m21 * ayDevice + matrix.m31 * azDevice
                worldY = matrix.m12 * axDevice + matrix.m22 * ayDevice + matrix.m32 * azDevice
            } else {
                worldX = matrix.m11 * axDevice + matrix.m12 * ayDevice + matrix.m13 * azDevice
                worldY = matrix.m21 * axDevice + matrix.m22 * ayDevice + matrix.m23 * azDevice
            }

            self.lock.lock()
            self.fusion.ingestHorizontalWorldAccel(axMps2: worldX, ayMps2: worldY,
                                                   rotationRateMag: rotationMag, uptime: uptime)
            self.lock.unlock()
        }
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
            onStatus?(motionManager.isDeviceMotionAvailable ? "惯导融合已启动" : "纯 GPS（无惯导）")
        case .denied, .restricted:
            onStatus?("定位未授权")
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        let accuracy = location.horizontalAccuracy
        let validFix = accuracy >= 0 && accuracy < 100
        lock.lock(); hasValidFix = validFix; lock.unlock()
        guard validFix else { return }

        let uptime = ProcessInfo.processInfo.systemUptime
        let fixAge = max(0, min(1.5, -location.timestamp.timeIntervalSinceNow))

        var measuredSpeed: Double?
        var effectiveAccuracy = location.speedAccuracy
        if location.speed >= 0 {
            measuredSpeed = location.speed
        } else if let previous = lastValidLocation, accuracy <= 35, previous.horizontalAccuracy <= 35 {
            // 冷启动或弱信号时 speed 为 -1，用位移/时间兜底。
            let interval = location.timestamp.timeIntervalSince(previous.timestamp)
            if interval >= 0.4, interval <= 3.0 {
                let distance = location.distance(from: previous)
                if distance >= 2.0, distance <= 90 {
                    measuredSpeed = distance / interval
                    effectiveAccuracy = max(3.0, max(accuracy, previous.horizontalAccuracy) / 5.0)
                } else if distance < 1.2, accuracy <= 20, previous.horizontalAccuracy <= 20 {
                    measuredSpeed = 0
                    effectiveAccuracy = 1.5
                }
            }
        }

        if let speed = measuredSpeed {
            lock.lock()
            fusion.ingestGPSSpeed(gpsSpeedMps: speed,
                                  speedAccuracyMps: effectiveAccuracy,
                                  fixAgeSeconds: fixAge,
                                  uptime: uptime,
                                  courseDegrees: location.course >= 0 ? location.course : nil,
                                  courseAccuracyDeg: location.courseAccuracy)
            lock.unlock()
        }

        lastValidLocation = location
        let kmh = speedKmh
        onStatus?(String(format: "融合 %.0f km/h", kmh))
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onStatus?("GPS 不可用")
    }
}
