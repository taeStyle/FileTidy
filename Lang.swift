// 화면 언어. 기본은 맥 언어를 따라가고(한국어 맥이면 한국어, 그 밖에는 영어), 앱에서 직접 고를 수도 있다.
import Foundation

enum Lang: String, CaseIterable, Identifiable {
    case auto, en, ko
    var id: String { rawValue }
    static let key = "language"
    /// 시험할 때 언어를 고정한다.
    nonisolated(unsafe) static var forced: Lang?

    static var choice: Lang {
        get { forced ?? UserDefaults.standard.string(forKey: key).flatMap(Lang.init) ?? .auto }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: key)
            // 메뉴처럼 macOS 가 그리는 글자도 다음 실행부터 같은 언어로 나오게 한다
            if newValue == .auto { UserDefaults.standard.removeObject(forKey: "AppleLanguages") }
            else { UserDefaults.standard.set([newValue.rawValue], forKey: "AppleLanguages") }
        }
    }
    static var korean: Bool {
        switch choice {
        case .ko: return true
        case .en: return false
        case .auto: return Locale.preferredLanguages.first?.hasPrefix("ko") ?? false
        }
    }
    /// 언어 고르는 메뉴에 보일 이름. 고른 언어와 상관없이 그 언어 이름으로 보인다.
    var name: String {
        switch self {
        case .auto: return T("맥 언어 따라가기", "Same as Mac")
        case .en: return "English"
        case .ko: return "한국어"
        }
    }
}

/// 한국어와 영어 중 지금 언어에 맞는 쪽을 고른다.
func T(_ ko: String, _ en: String) -> String { Lang.korean ? ko : en }
