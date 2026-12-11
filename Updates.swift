import AppKit
import Sparkle

/// 자동 업데이트(Sparkle 2). 하루에 한 번 새 버전을 확인하고, 있으면 설치할지 묻는다.
/// 피드 주소와 공개 키는 Info.plist 의 SUFeedURL, SUPublicEDKey 에 있다.
/// 업데이트 파일은 EdDSA 로 서명되어 있어서, 서명이 맞지 않으면 설치하지 않는다.
@MainActor
enum Updates {
    private static let driver = UpdateDriverDelegate()
    static let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: driver)

    /// 앱이 켜질 때 한 번 부른다. 이때부터 정해진 간격으로 확인한다.
    static func start() { _ = controller }

    /// 사용자가 직접 누른 "업데이트 확인".
    static func check() {
        NSApp.activate(ignoringOtherApps: true)
        controller.checkForUpdates(nil)
    }

    static var title: String { T("업데이트 확인…", "Check for Updates…") }

    /// AppKit 메뉴에 넣을 항목.
    static func menuItem() -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)), keyEquivalent: "")
        i.target = controller
        return i
    }
}

/// 메뉴 막대 앱은 창이 뒤에 숨기 쉬워서, 업데이트 창을 띄울 때 앱을 앞으로 가져온다.
final class UpdateDriverDelegate: NSObject, SPUStandardUserDriverDelegate {
    var supportsGentleScheduledUpdateReminders: Bool { true }
    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if handleShowingUpdate { NSApp.activate(ignoringOtherApps: true) }
    }
}
