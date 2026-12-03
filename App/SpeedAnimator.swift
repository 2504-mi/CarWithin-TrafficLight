import Foundation

/// 显示层速度平滑器：移植 NinebotDash 的临界阻尼弹簧（zeta = 1，无过冲）。
///
/// GPS 上报只有 1 Hz 且带抖动，直接拿去画指针会一顿一顿甚至跳变。
/// 这里把原始速度当作弹簧目标，每帧用解析解推进，并限制上升/下降斜率，
/// 因此 8–14 帧内平滑追上，视觉上连续。
final class SpeedAnimator {
    private var speed: Double = 0
    private var velocity: Double = 0
    private var initialized = false

    /// 自然角频率，越大跟手越快。
    var omega: Double = 14.5
    /// 每秒最大视觉上升 / 下降速率（km/h per second）。
    var maxSlewUp: Double = 46
    var maxSlewDown: Double = 60

    var displayedSpeed: Double { speed }

    func reset(to value: Double = 0) {
        initialized = true
        speed = max(0, value)
        velocity = 0
    }

    /// target 是原始传感器速度（km/h），dt 是距上一帧的秒数。
    @discardableResult
    func update(target: Double, dt: Double) -> Double {
        guard dt > 0 else { return speed }
        // 后台线程被调度延迟时 dt 可能很大，钳到 0.5s，避免整段位移一次性跳过
        let step = min(max(dt, 0.02), 0.5)
        let t = max(0, target)

        if !initialized {
            initialized = true
            speed = t
            velocity = 0
            return speed
        }

        let error = t - speed
        let w = omega
        // 临界阻尼二阶系统的解析解，任意 dt 都稳定
        let e = exp(-w * step)
        let c1 = -error
        let c2 = velocity - w * error
        let newError = -(c1 + c2 * step) * e
        var proposed = t - newError
        var proposedVelocity = (c2 - w * (c1 + c2 * step)) * e

        // 斜率上限：GPS 大幅跳变时铺开成多帧
        let delta = proposed - speed
        let up = maxSlewUp * step
        let down = maxSlewDown * step
        if delta > up {
            proposed = speed + up
            proposedVelocity = maxSlewUp
        } else if delta < -down {
            proposed = speed - down
            proposedVelocity = -maxSlewDown
        }

        speed = max(0, proposed)
        velocity = proposedVelocity

        // 停车时干脆归零，避免停在 1 km/h
        if t < 0.6, speed < 0.9 {
            speed = 0
            velocity = 0
        }
        return speed
    }
}
