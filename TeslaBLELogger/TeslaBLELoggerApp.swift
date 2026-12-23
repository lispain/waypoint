import SwiftUI

@main
struct TeslaBLELoggerApp: App {
    @StateObject private var model = AppModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                // 단축어·자동화에서 drivelog://start 를 열면 차량에 연결한다.
                .onOpenURL { url in
                    model.handleOpenURL(url)
                }
                // 앱을 열거나 포그라운드로 올라올 때, 설정이 켜져 있으면 알아서 차량에 연결한다.
                .onChange(of: scenePhase) { phase in
                    // 백그라운드 주차 대기 중에는 위치 업데이트를 멈추도록 위치 프로필을 조정한다.
                    model.handleScenePhase(isForeground: phase != .background)
                    if phase == .active {
                        model.autoStartLogging()
                    }
                }
        }
    }
}
