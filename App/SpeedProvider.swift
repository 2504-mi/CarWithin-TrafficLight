import CoreLocation
import Foundation

/// GPS 测速：只用于仪表叠加层显示车速，不参与任何车辆控制。
///
/// 骑行时 iPhone 通常锁屏放口袋，App 会退到后台；如果不申请后台定位，
/// 系统会立刻停掉定位更新，仪表上的速度就会一直冻在 0。
final class SpeedProvider: NSObject, CLLocationManagerDelegate {
    var onChange: ((Double) -> Void)?
    /// 定位健康状态文案，供仪表角标显示（便于判断是否在收星）。
    var onStatus: ((String) -> Void)?

    private let manager = CLLocationManager()
    private var lastLocation: CLLocation?
    private(set) var speedKmh: Double = 0
    private(set) var hasFix = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        manager.distanceFilter = 1
        manager.pausesLocationUpdatesAutomatically = false
        // 只有 Info.plist 里声明了 location 后台模式才能设置，否则会抛异常。
        let modes = Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String] ?? []
        if modes.contains("location") {
            manager.allowsBackgroundLocationUpdates = true
            manager.showsBackgroundLocationIndicator = true
        }
    }

    func start() {
        switch manager.authorizationStatus {
        case .notDetermined:
            manager.requestWhenInUseAuthorization()
        case .denied, .restricted:
            onStatus?("定位未授权")
        default:
            break
        }
        manager.startUpdatingLocation()
        if manager.authorizationStatus == .authorizedWhenInUse || manager.authorizationStatus == .authorizedAlways {
            onStatus?("GPS 定位中")
        }
    }

    func stop() {
        manager.stopUpdatingLocation()
        lastLocation = nil
        hasFix = false
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways:
            manager.startUpdatingLocation()
            onStatus?("GPS 定位中")
        case .denied, .restricted:
            onStatus?("定位未授权")
        default:
            break
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard let location = locations.last else { return }
        hasFix = location.horizontalAccuracy >= 0 && location.horizontalAccuracy < 100

        let kmh: Double
        if location.speed >= 0, location.speedAccuracy >= 0 {
            kmh = location.speed * 3.6
        } else if let previous = lastLocation {
            // 部分机型/弱信号下 speed 恒为 -1，用位移除以时间兜底。
            let interval = location.timestamp.timeIntervalSince(previous.timestamp)
            kmh = (interval > 0.4 && interval < 8)
                ? max(0, location.distance(from: previous) / interval * 3.6)
                : speedKmh
        } else {
            kmh = 0
        }

        lastLocation = location
        speedKmh = kmh
        onChange?(kmh)
        onStatus?(hasFix ? String(format: "GPS %.0f km/h", kmh) : "GPS 无信号")
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        onStatus?("GPS 不可用")
    }
}
