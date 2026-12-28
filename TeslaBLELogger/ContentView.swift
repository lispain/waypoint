import SwiftUI
import UIKit
import Combine
import CoreBluetooth
import CoreLocation

struct ContentView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        TabView(selection: $model.selectedTab) {
            DestinationView()
                .tabItem { Label("목적지", systemImage: "location.north.fill") }
                .tag(0)
            SettingsView()
                .tabItem { Label("설정", systemImage: "key.fill") }
                .tag(1)
        }
        .tint(DriveTheme.blue)
        .environment(\.colorScheme, .dark)
    }
}

// MARK: - 설정 탭 (웨이포인트: 목적지 전송에 필요한 것만)

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    @AppStorage(DriveSettingsKey.autoConnectOnLaunch) private var autoConnectOnLaunch = true

    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase

    @State private var showPairing = false
    @State private var showKakaoGuide = false
    @State private var showKakaoNativeGuide = false
    @State private var showGuide = false
    /// 완료된 설정 카드를 펼쳤는지(false)·접었는지(true) 수동 조정. nil이면 완료 여부를 따른다.
    @State private var permissionExpandedOverride: Bool?
    @State private var vehicleExpandedOverride: Bool?
    @State private var placesExpandedOverride: Bool?
    @State private var locationStatus: CLAuthorizationStatus = .notDetermined
    @State private var bluetoothAuth: CBManagerAuthorization = .notDetermined

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DriveScreenHeader(title: "설정", subtitle: "연결과 주소를 정해요")
                    setupProgressCard
                    permissionSection
                    vehicleSection
                    placesSection
                    kakaoKeySection
                    guideSection
                    legalSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 28)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
        }
        .sheet(isPresented: $showGuide) {
            WaypointGuideSheet()
        }
        .environment(\.colorScheme, .dark)
        .onAppear { refreshPermissionStatus() }
        .onChange(of: scenePhase) { phase in
            if phase == .active { refreshPermissionStatus() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            refreshPermissionStatus()
        }
    }

    // MARK: 초기 설정 진행률

    /// 필수 권한·차량 연결/페어링·집·회사 주소·카카오 REST 키 중 완료한 개수.
    private var setupCompletedCount: Int {
        [permissionsAllGood, vehicleSetupDone, placesReady, kakaoKeyEntered].filter { $0 }.count
    }

    /// 설정 탭 맨 위의 '초기 설정 진행률' 한 줄 카드(N / 4 완료).
    private var setupProgressCard: some View {
        let done = setupCompletedCount
        return DriveCard(spacing: 0, padding: 14) {
            HStack(spacing: 10) {
                Text("초기 설정 진행률")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Spacer(minLength: 8)
                Text("\(done) / 4 완료")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(done == 0 ? DriveTheme.orange : DriveTheme.green)
            }
        }
    }

    /// 접어 둔 설정 카드의 머리줄. 완료된 항목은 초록 '완료' 배지를 붙이고 기본으로 접어 둔다.
    private func setupCardHeader(title: String, done: Bool, expanded: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            if done {
                Text("완료")
                    .font(.system(size: 12, weight: .heavy))
                    .foregroundStyle(DriveTheme.green)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(DriveTheme.greenDeep.opacity(0.55))
                    .clipShape(Capsule())
            }
            Image(systemName: "chevron.right")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(DriveTheme.textTertiary)
                .rotationEffect(.degrees(expanded ? 90 : 0))
        }
        .contentShape(Rectangle())
    }

    // MARK: 필수 권한 설정

    /// 설정 탭의 '필수 권한 (위치 · 블루투스)' 카드.
    /// 백그라운드 경유지 자동 전환에는 위치 '앱을 사용하는 동안' 권한과 블루투스 허용이 필요하다(화면이 꺼져도 백그라운드 위치 모드로 계속 수신).
    /// 둘 다 허용되면 초록 '완료' 배지와 함께 한 줄로 접어 두고, 탭하면 펼쳐 수정할 수 있다.
    private var permissionSection: some View {
        let done = permissionsAllGood
        let expanded = permissionExpandedOverride ?? !done
        return DriveCard(spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { permissionExpandedOverride = !expanded }
            } label: {
                setupCardHeader(title: "필수 권한 (위치 · 블루투스)", done: done, expanded: expanded)
            }
            .buttonStyle(.plain)
            if expanded {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "exclamationmark.shield.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(done ? DriveTheme.green : DriveTheme.orange)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("경유지 자동 전환에 꼭 필요해요")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DriveTheme.textPrimary)
                        Text("화면이 꺼져 있거나 다른 앱을 보는 동안에도 경유지를 자동으로 바꾸려면 아래 두 권한을 허용해 주세요.")
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                DriveHairline()
                DriveInfoRow(title: "위치 권한",
                             subtitle: "'앱을 사용하는 동안' 허용 (화면 꺼짐·다른 앱 사용 중 자동 전환)") {
                    Text(locationStatusInfo.text)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(locationStatusInfo.color)
                }
                Text("'앱을 사용하는 동안'으로 허용하면 되고, 경로·자동 전환이 켜진 뒤에는 화면이 꺼져 있거나 다른 앱을 보는 동안에도 백그라운드 위치 모드로 경유지 자동 전환이 이어져요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text("설정 → 웨이포인트 → 위치 → 앱을 사용하는 동안")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DriveTheme.blue)
                if locationStatus == .notDetermined {
                    DriveTextButton(title: "위치 권한 요청하기", tint: DriveTheme.blue) {
                        model.locationManager.requestPermission()
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { refreshPermissionStatus() }
                    }
                }
                DriveHairline()
                DriveInfoRow(title: "블루투스",
                             subtitle: "허용 필수 · 화면이 꺼져도 차량 연결·목적지 전송 유지") {
                    Text(bluetoothStatusInfo.text)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(bluetoothStatusInfo.color)
                }
                DrivePrimaryButton(title: "iOS 설정 열기", tint: DriveTheme.blue) {
                    openSystemSettings()
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: DriveTheme.radius, style: .continuous)
                .stroke(DriveTheme.orange.opacity(done ? 0 : 0.4), lineWidth: 1)
        )
    }

    private func refreshPermissionStatus() {
        locationStatus = model.locationManager.authorizationStatus
        bluetoothAuth = CBManager.authorization
    }

    private func openSystemSettings() {
        if let url = URL(string: UIApplication.openSettingsURLString) {
            UIApplication.shared.open(url)
        }
    }

    private var permissionsAllGood: Bool {
        (locationStatus == .authorizedWhenInUse || locationStatus == .authorizedAlways)
            && bluetoothAuth == .allowedAlways
    }

    private var locationStatusInfo: (text: String, color: Color) {
        switch locationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            return ("앱 사용 중", DriveTheme.green)
        case .denied, .restricted:
            return ("거부됨", DriveTheme.orange)
        case .notDetermined:
            return ("설정 필요", DriveTheme.orange)
        @unknown default:
            return ("설정 필요", DriveTheme.orange)
        }
    }

    private var bluetoothStatusInfo: (text: String, color: Color) {
        switch bluetoothAuth {
        case .allowedAlways:
            return ("허용됨", DriveTheme.green)
        case .denied, .restricted:
            return ("거부됨", DriveTheme.orange)
        case .notDetermined:
            return ("설정 필요", DriveTheme.orange)
        @unknown default:
            return ("설정 필요", DriveTheme.orange)
        }
    }

    // MARK: 차량 연결

    /// '차량 연결 · 자동 연결' 카드. VIN 등록과 키 저장이 끝났으면 초록 '완료' 배지와 함께 접는다.
    private var vehicleSection: some View {
        let done = vehicleSetupDone
        let expanded = vehicleExpandedOverride ?? !done
        return DriveCard(spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { vehicleExpandedOverride = !expanded }
            } label: {
                setupCardHeader(title: "차량 연결 · 자동 연결", done: done, expanded: expanded)
            }
            .buttonStyle(.plain)
            if expanded {
                DriveHairline()
                DriveInfoRow(title: "블루투스 (\(model.vehicleName))",
                             subtitle: model.vin.isEmpty ? "VIN을 넣고 키를 등록하세요" : "키 등록 완료 · 자동 연결") {
                    Text(bluetoothState.text)
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(bluetoothState.color)
                }
                DriveHairline()
                DriveToggleRow(title: "앱 열면 자동 연결",
                               subtitle: "VIN이 등록돼 있으면 앱을 열 때 차량에 연결해요",
                               isOn: $autoConnectOnLaunch)
                if autoConnectOnLaunch {
                    Text("앱을 열거나 포그라운드로 올라오면 VIN으로 알아서 연결해요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textTertiary)
                }
                DriveHairline()
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) { showPairing.toggle() }
                } label: {
                    DriveDisclosureRow(title: "차량 등록 · 페어링",
                                       subtitle: "VIN, 차량 이름, 키 등록",
                                       isExpanded: showPairing)
                }
                .buttonStyle(.plain)
                if showPairing {
                    pairingFields
                }
            }
        }
    }

    private var pairingFields: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("VIN (17자리)", text: $model.vin)
                .textInputAutocapitalization(.characters)
                .autocorrectionDisabled()
                .driveField()
            TextField("차량 이름", text: $model.vehicleName)
                .autocorrectionDisabled()
                .driveField()
            Toggle("소유자 권한으로 등록", isOn: $model.pairAsOwner)
                .tint(DriveTheme.green)
                .font(.system(size: 14))
                .foregroundStyle(DriveTheme.textSecondary)
            DrivePrimaryButton(title: "차량에 키 등록 요청",
                               tint: DriveTheme.blue,
                               enabled: !model.vin.isEmpty) {
                model.requestPairing()
            }
            Text("1. 차량 근처에서 위 버튼을 누르세요.\n2. 차량 화면에 키 추가 안내가 뜨면 카드키를 센터콘솔에 대고 승인하세요.\n3. 승인 후 앱으로 돌아오면 차량과 연결됩니다.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
            Text(model.statusText)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textTertiary)
            Button(role: .destructive) {
                model.resetKey()
            } label: {
                Text("저장된 키 삭제")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DriveTheme.red)
            }
            .buttonStyle(.plain)
            Text("키를 지우면 차량 설정에서도 이 키를 삭제해야 합니다.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textTertiary)
        }
        .padding(.top, 4)
    }

    // MARK: 집 / 회사 주소

    /// '집 · 회사 주소' 카드. 둘 다 저장되면 초록 '완료' 배지와 함께 접고, 탭하면 주소 입력란을 펼친다.
    private var placesSection: some View {
        let done = placesReady
        let expanded = placesExpandedOverride ?? !done
        return DriveCard(spacing: 14) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { placesExpandedOverride = !expanded }
            } label: {
                setupCardHeader(title: "집 · 회사 주소", done: done, expanded: expanded)
            }
            .buttonStyle(.plain)
            if expanded {
                DriveHairline()
                PlaceFieldsView(title: "집", name: $model.homeName, address: $model.homeAddress,
                                latitude: $model.homeLatitudeText, longitude: $model.homeLongitudeText)
                Divider().overlay(DriveTheme.stroke)
                PlaceFieldsView(title: "회사", name: $model.companyName, address: $model.companyAddress,
                                latitude: $model.companyLatitudeText, longitude: $model.companyLongitudeText)
            }
        }
    }

    // MARK: 카카오 API 키 (REST · 네이티브 한 카드)

    /// REST API 키와 네이티브 앱 키(선택)를 한 카드로 묶는다.
    /// 각 키의 상태 배지(입력됨 초록 / 미입력 주황)와 접이식 발급 방법 안내를 유지한다.
    private var kakaoKeySection: some View {
        DriveCard(spacing: 12) {
            HStack(spacing: 8) {
                Text("카카오 API 키")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Spacer(minLength: 8)
                statusBadge(kakaoKeyCountState.text, kakaoKeyCountState.color)
            }
            DriveHairline()
            DriveInfoRow(title: "REST API 키",
                         subtitle: "장소 · 주소 검색 및 추천경로") {
                statusBadge(kakaoKeyState.text, kakaoKeyState.color)
            }
            SecureField("Kakao REST API 키", text: $model.kakaoKey)
                .autocorrectionDisabled()
                .driveField()
            Text("목적지 검색과 주소로 좌표 찾기에 쓰는 키예요. 키는 이 폰에만 저장됩니다.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showKakaoGuide.toggle() }
            } label: {
                DriveDisclosureRow(title: "발급 방법 보기",
                                   subtitle: "무료 · 약 2분 소요",
                                   isExpanded: showKakaoGuide)
            }
            .buttonStyle(.plain)
            if showKakaoGuide {
                kakaoGuide
            }
            DriveHairline()
            DriveInfoRow(title: "네이티브 앱 키 (선택)",
                         subtitle: "팝업 지도 표시용 · 미입력 시 텍스트만") {
                statusBadge(kakaoNativeKeyState.text, kakaoNativeKeyState.color)
            }
            SecureField("Kakao 네이티브 앱 키", text: $model.kakaoNativeKey)
                .autocorrectionDisabled()
                .driveField()
            Text("추천경로 확인 팝업의 카카오 지도(KNSDK)를 그릴 때 쓰는 키예요. REST API 키와 다른 키라 따로 넣어야 해요. 키가 없으면 팝업에 설정 안내가 나오고 추천경로 정보는 아래에 그대로 보여요. 키는 이 폰에만 저장됩니다.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                withAnimation(.easeInOut(duration: 0.2)) { showKakaoNativeGuide.toggle() }
            } label: {
                DriveDisclosureRow(title: "발급 방법 보기",
                                   subtitle: "같은 카카오 앱에서 무료 · 약 3분 소요",
                                   isExpanded: showKakaoNativeGuide)
            }
            .buttonStyle(.plain)
            if showKakaoNativeGuide {
                kakaoNativeGuide
            }
        }
    }

    /// 상태 배지(입력됨 초록 / 미입력 주황 등).
    private func statusBadge(_ text: String, _ color: Color) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .heavy))
            .foregroundStyle(color)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(color.opacity(0.18))
            .clipShape(Capsule())
    }

    /// 카카오 REST API 키 발급 안내(접힘 기본). 개발자센터에서 REST API 키만 복사하면 된다.
    private var kakaoGuide: some View {
        VStack(alignment: .leading, spacing: 10) {
            kakaoGuideStep("1", "카카오 디벨로퍼스(developers.kakao.com)에 접속해 카카오 계정으로 로그인하세요.")
            kakaoGuideStep("2", "상단 [내 애플리케이션] → [애플리케이션 추가하기]를 누르고 앱 이름(예: 웨이포인트)과 사업자명을 입력해 만듭니다.")
            kakaoGuideStep("3", "만든 앱을 열고 왼쪽 [앱 키] 메뉴에서 REST API 키 옆 [복사]를 누르세요.")
            kakaoGuideStep("4", "(참고) 장소·주소 검색(로컬 API)과 추천경로 계산은 별도 유료 결제 없이 기본 무료 호출량으로 바로 쓸 수 있어요. 추천경로 확인 팝업에 카카오 지도를 띄우려면 같은 앱의 네이티브 앱 키와 iOS 번들 ID(com.lispain.waypoint) 등록이 필요해요.")
            kakaoGuideStep("5", "복사한 키를 위 입력칸에 붙여 넣으면 끝! 키는 외부로 전송되지 않고 이 폰에만 저장돼요.")
            Text("검색이 실패(HTTP 401/403)하면 복사한 키가 REST API 키가 맞는지(JavaScript·네이티브·Admin 키 아님) 확인하고, [제품 설정] → [카카오맵]이 켜져 있는지도 확인해 주세요.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
            Button {
                openURL(URL(string: "https://developers.kakao.com/console/app")!)
            } label: {
                Text("developers.kakao.com 열기")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.blue)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    private func kakaoGuideStep(_ number: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(number)
                .font(.system(size: 11, weight: .heavy))
                .foregroundStyle(Color.white)
                .frame(width: 18, height: 18)
                .background(DriveTheme.blue)
                .clipShape(Circle())
            Text(text)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 카카오 네이티브 앱 키 발급 안내 (추천경로 확인 팝업 지도)

    /// 추천경로 확인 팝업의 카카오 지도(KNMapView)는 KNSDK 초기화에 네이티브 앱 키가 필요하다.
    /// REST API 키와 별개 키라 같은 카드 안에서 따로 입력받는다.

    /// 카카오 네이티브 앱 키 발급 안내(접힘 기본).
    /// 추천경로 확인 팝업의 카카오 지도(KNSDK) 초기화에 쓰는 키라 REST API 키와 발급 절차가 다르다.
    private var kakaoNativeGuide: some View {
        VStack(alignment: .leading, spacing: 10) {
            kakaoGuideStep("1", "카카오 디벨로퍼스(developers.kakao.com)에 접속해 카카오 계정으로 로그인하세요.")
            kakaoGuideStep("2", "상단 [내 애플리케이션]에서 REST API 키를 발급받은 그 앱을 선택하세요. 앱이 없으면 [애플리케이션 추가하기]로 앱 이름(예: 웨이포인트)과 사업자명을 입력해 새로 만드세요.")
            kakaoGuideStep("3", "왼쪽 [앱 설정] → [플랫폼] → [iOS 플랫폼 등록]을 열고 번들 ID com.lispain.waypoint를 입력해 등록하세요. 이 번들 ID를 등록해야 네이티브 앱 키가 동작해요.")
            kakaoGuideStep("4", "왼쪽 [제품 설정] → [카카오내비]를 켜세요(사용 설정 ON). 지도·경로 안내 SDK(KNSDK)에 필요해요.")
            kakaoGuideStep("5", "왼쪽 [앱 키] 메뉴에서 네이티브 앱 키 옆 [복사]를 누르세요. REST API 키가 아니라 네이티브 앱 키예요.")
            kakaoGuideStep("6", "복사한 키를 위 입력칸에 붙여 넣으면 끝! 키는 외부로 전송되지 않고 이 폰의 iOS Keychain에만 저장돼요.")
            Text("키가 없거나 초기화에 실패해도 검색·추천경로·전송은 그대로 동작하고, 팝업의 지도 자리에 안내 문구만 표시돼요.")
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.orange)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                openURL(URL(string: "https://developers.kakao.com/console/app")!)
            } label: {
                Text("developers.kakao.com 열기")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.blue)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.top, 2)
    }

    // MARK: 사용법 · 기능 안내

    private var guideSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "도움말")
            DriveCard(spacing: 10) {
                Button {
                    showGuide = true
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: "questionmark.circle.fill")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DriveTheme.blue)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("사용법 · 기능 안내")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(DriveTheme.textPrimary)
                            Text("처음 설정, 검색, 즐겨찾기, 경유지 자동 전환까지 한눈에")
                                .font(.system(size: 12))
                                .foregroundStyle(DriveTheme.textSecondary)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(DriveTheme.textTertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("사용법 · 기능 안내")
            }
        }
    }

    // MARK: 앱 정보 · 고지

    private var legalSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "앱 정보 · 라이선스 · 고지")
            DriveCard(spacing: 10) {
                HStack {
                    Text("웨이포인트")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Spacer(minLength: 8)
                    Text(WaypointAppInfo.versionText)
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                DriveHairline()
                legalText(WaypointAppInfo.unofficialNotice)
                legalText(WaypointAppInfo.safetyNotice)
                legalText(WaypointAppInfo.privacyNotice)
                legalText(WaypointAppInfo.licenseNotice)
            }
        }
    }

    private func legalText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(DriveTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: 상태

    private var bluetoothState: (text: String, color: Color) {
        guard model.isLogging else {
            if model.vin.isEmpty { return ("미등록", DriveTheme.textTertiary) }
            return ("대기", DriveTheme.textSecondary)
        }
        // 실제 연결 상태 기준: 서비스가 연결됨이고 최근(12초 이내) BLE 샘플이 들어왔을 때만 초록 '연결됨'.
        // BLE가 끊겨 재연결 중이거나 샘플이 12초 이상 끊기면 주황 '연결 대기 중'.
        if model.service.status == .connected, model.isBLESampleFresh {
            return ("연결됨", DriveTheme.green)
        }
        return ("연결 대기 중", DriveTheme.orange)
    }

    private var kakaoKeyEntered: Bool {
        !model.kakaoKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var kakaoNativeKeyEntered: Bool {
        !model.kakaoNativeKey.trimmingCharacters(in: .whitespaces).isEmpty
    }

    private var kakaoKeyState: (text: String, color: Color) {
        kakaoKeyEntered ? ("입력됨", DriveTheme.green) : ("미입력", DriveTheme.orange)
    }

    private var kakaoNativeKeyState: (text: String, color: Color) {
        kakaoNativeKeyEntered ? ("입력됨", DriveTheme.green) : ("미입력", DriveTheme.orange)
    }

    /// 카카오 API 키 카드 머리줄의 배지: 두 키 중 몇 개를 입력했는지.
    private var kakaoKeyCountState: (text: String, color: Color) {
        let count = [kakaoKeyEntered, kakaoNativeKeyEntered].filter { $0 }.count
        if count == 2 { return ("모두 입력됨", DriveTheme.green) }
        if count == 1 { return ("1개 입력됨", DriveTheme.orange) }
        return ("미입력", DriveTheme.orange)
    }

    /// 차량 연결/페어링 완료: VIN 17자리가 등록되고 차량 BLE 개인키가 저장돼 있음.
    private var vehicleSetupDone: Bool {
        model.vin.count == 17 && model.service.hasStoredKey
    }

    private var placesReady: Bool {
        model.homePlace != nil && model.companyPlace != nil
    }
}

