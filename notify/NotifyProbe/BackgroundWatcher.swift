import CoreLocation
import Foundation

/// 答えを待つ間だけ、位置情報の更新を使ってアプリを裏で動かし続ける。
/// 位置の値は使わない・記録しない・送らない（受け取ったら捨てる）。精度は一番低くして電池の消費を抑える。
@MainActor
final class BackgroundWatcher: NSObject, CLLocationManagerDelegate {
    private let manager = CLLocationManager()
    private var session: CLBackgroundActivitySession?
    private(set) var running = false
    var onAuthorizationChange: ((String) -> Void)?

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyThreeKilometers
        manager.distanceFilter = kCLDistanceFilterNone
        manager.pausesLocationUpdatesAutomatically = false
        manager.activityType = .other
    }

    var authorizationText: String { Self.text(manager.authorizationStatus) }

    func requestPermission() {
        manager.requestWhenInUseAuthorization()
    }

    /// 位置の更新を使っている理由（10 分の見張り、待ち受け）。全部がやめたら止める。
    private var holders: Set<String> = []

    /// 動かし続ける理由を足す。アプリが前面にいるうちに呼ぶ（「使用中のみ許可」でも裏で続けられるように）。
    /// - Returns: 始められたか（位置の許可がないと始められない）
    @discardableResult
    func acquire(_ holder: String) -> Bool {
        if running {
            holders.insert(holder)
            return true
        }
        switch manager.authorizationStatus {
        case .authorizedWhenInUse, .authorizedAlways: break
        default: return false
        }
        holders.insert(holder)
        running = true
        // iOS 17 以降: 使用中のみ許可でも、裏に回った後の更新を続けるための宣言
        session = CLBackgroundActivitySession()
        manager.allowsBackgroundLocationUpdates = true
        manager.showsBackgroundLocationIndicator = true
        manager.startUpdatingLocation()
        return true
    }

    /// 理由を外す。ほかに理由が残っていなければ止める。
    func release(_ holder: String) {
        holders.remove(holder)
        guard running, holders.isEmpty else { return }
        running = false
        manager.stopUpdatingLocation()
        manager.allowsBackgroundLocationUpdates = false
        session?.invalidate()
        session = nil
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        // 位置は使わない。アプリを動かし続けるためだけに更新を受ける。
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let text = Self.text(manager.authorizationStatus)
        Task { @MainActor in self.onAuthorizationChange?(text) }
    }

    nonisolated private static func text(_ status: CLAuthorizationStatus) -> String {
        switch status {
        case .notDetermined: return "未確認"
        case .restricted: return "制限あり"
        case .denied: return "拒否"
        case .authorizedAlways: return "常に許可"
        case .authorizedWhenInUse: return "使用中のみ許可"
        @unknown default: return "不明"
        }
    }
}
