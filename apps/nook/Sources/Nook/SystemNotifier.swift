import Foundation
import UserNotifications

/// 시스템 알림 통로 하나. 에이전트 실행 · 거부(#1468)와 업데이트 결과(#1470)가 같이 쓴다.
/// 권한은 처음 알릴 때 한 번 묻고, 그 뒤로는 설정만 본다. 권한이 없으면 띄우지 않고 granted=false 를 돌려준다.
final class SystemNotifier {
    private var askedPermission = false

    /// 지금 알림 권한(묻지 않는다). nil 이면 아직 묻지 않았다. 설정의 에이전트 섹션이 연 때마다 본다.
    func authorization(_ completion: @escaping (Bool?) -> Void) {
        UNUserNotificationCenter.current().getNotificationSettings { settings in
            let allowed: Bool?
            switch settings.authorizationStatus {
            case .authorized, .provisional: allowed = true
            case .notDetermined: allowed = nil
            default: allowed = false
            }
            DispatchQueue.main.async { completion(allowed) }
        }
    }

    /// macOS 시스템 설정의 Nook 알림 화면.
    static var settingsURL: URL? {
        URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension?id=\(Bundle.main.bundleIdentifier ?? "")")
    }

    func post(title: String, body: String, granted: @escaping (Bool) -> Void = { _ in }) {
        let center = UNUserNotificationCenter.current()
        let deliver = { (allowed: Bool) in
            DispatchQueue.main.async { granted(allowed) }
            guard allowed else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
        if askedPermission {
            center.getNotificationSettings { settings in
                deliver(settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional)
            }
        } else {
            askedPermission = true
            center.requestAuthorization(options: [.alert, .sound]) { allowed, _ in deliver(allowed) }
        }
    }
}
