import SwiftUI

/// 웨이포인트 사용법 · 기능 안내 시트.
/// 목적지 화면 오른쪽 위 `?` 버튼과 설정 탭의 '사용법 · 기능 안내'에서 열린다.
struct WaypointGuideSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DriveScreenHeader(title: "사용법 · 기능 안내",
                                      subtitle: "목적지를 차량 내비로 바로 보내요")
                    setupSection
                    featureSection
                    privacySection
                    noticeSection
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DriveTheme.blue)
                }
            }
            .toolbarBackground(DriveTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
        }
        .environment(\.colorScheme, .dark)
    }

    // MARK: 처음 설정

    private var setupSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "처음 설정 (4단계)")
            DriveCard(spacing: 12) {
                permissionCallout
                DriveHairline()
                setupStep(number: "1", title: "차량 등록",
                          text: "설정에서 VIN 17자리를 넣고 '차량에 키 등록 요청'을 누른 뒤, 차량 화면 안내에 따라 카드키를 센터콘솔에 대고 승인하세요.")
                DriveHairline()
                setupStep(number: "2", title: "Kakao REST API 키 입력",
                          text: "무료로 발급받은 REST API 키를 설정에 넣으세요. 발급 방법은 설정의 '발급 방법 보기'에 단계별로 있어요.")
                DriveHairline()
                setupStep(number: "3", title: "카카오 네이티브 앱 키 입력 (선택)",
                          text: "추천경로 확인 팝업에 카카오 지도를 띄우려면 같은 카카오 앱의 네이티브 앱 키가 필요해요. [앱 설정] → [플랫폼] → [iOS 플랫폼 등록]에 번들 ID com.lispain.waypoint를 등록하고, [제품 설정] → [카카오내비]를 켠 뒤, [앱 키]에서 네이티브 앱 키를 복사해 설정에 넣으세요. 자세한 순서는 설정의 '카카오 네이티브 앱 키' → '발급 방법 보기'에 있어요.")
                DriveHairline()
                setupStep(number: "4", title: "집 · 회사 주소 설정",
                          text: "설정 > 주소 설정에서 주소를 넣고 '주소로 좌표 찾기'를 누르면 좌표까지 채워져요.")
            }
        }
    }

    /// 처음 설정 카드 맨 위의 필수 권한 안내.
    private var permissionCallout: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(DriveTheme.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text("필수 권한: 위치 '앱을 사용하는 동안' + 블루투스 허용")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text("설정 탭 맨 위 '필수 권한 설정'에서 상태를 확인하세요. 위치를 '앱을 사용하는 동안'으로 허용하면 되고, 경로·자동 전환이 켜진 뒤에는 화면이 꺼져 있거나 다른 앱을 보는 동안에도 백그라운드 위치 모드로 경유지 자동 전환이 이어져요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(12)
        .background(DriveTheme.orange.opacity(0.12))
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func setupStep(number: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Text(number)
                .font(.system(size: 12, weight: .heavy))
                .foregroundStyle(Color.white)
                .frame(width: 22, height: 22)
                .background(DriveTheme.blue)
                .clipShape(Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 기능 안내

    private var featureSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "기능 안내")
            DriveCard(spacing: 12) {
                featureRow(icon: "magnifyingglass",
                           title: "장소 · 주소 검색",
                           text: "장소명뿐 아니라 도로명(신주소)·지번(구주소)도 바로 검색해 목적지나 경유지로 추가할 수 있어요.")
                DriveHairline()
                featureRow(icon: "house.fill",
                           title: "집 · 회사 즐겨찾기",
                           text: "한 번 누르면 바로 선택되고, 빠르게 두 번 누르면 출근/퇴근 경로를 열어요. 경유지 최대 2곳과 순서, 자동 전환 거리(1~5km)를 저장해 둘 수 있어요.")
                DriveHairline()
                featureRow(icon: "line.3.horizontal",
                           title: "경유지 & 순서 변경",
                           text: "경유지를 최대 5곳까지 추가하고, 카드 오른쪽 핸들을 끌어 순서를 바꿀 수 있어요.")
                DriveHairline()
                featureRow(icon: "location.north.line.fill",
                           title: "경유지 자동 전환",
                           text: "경유지 근처 설정한 거리 안에 들어오면 다음 목적지를 차량 내비로 자동 전송해요. 자동 전송은 차량과 BLE로 연결돼 있을 때만 동작해요.")
            }
        }
    }

    private func featureRow(icon: String, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(DriveTheme.blue)
                .frame(width: 26, height: 26)
                .background(DriveTheme.blue.opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text(text)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    // MARK: 개인 정보 안내

    private var privacySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "개인 정보 안내")
            DriveCard(spacing: 10) {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DriveTheme.green)
                    Text(WaypointAppInfo.privacyNotice)
                        .font(.system(size: 13))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    // MARK: 앱 정보 · 고지

    private var noticeSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            DriveSectionTitle(text: "앱 정보 · 고지")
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
                noticeText(WaypointAppInfo.unofficialNotice)
                noticeText(WaypointAppInfo.safetyNotice)
                noticeText(WaypointAppInfo.licenseNotice)
            }
        }
    }

    private func noticeText(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12))
            .foregroundStyle(DriveTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 앱 버전과 공통 고지 문구(설정 탭 · 사용법 시트 공용).
enum WaypointAppInfo {
    // 번들 정보는 실행 중 바뀌지 않으므로 한 번만 읽어 둔다.
    static let versionText: String = {
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        return "v\(version) (\(build))"
    }()

    static let unofficialNotice = "비공식 앱 안내: Tesla, Inc.와 제휴·승인 관계가 없는 비공식 개인 프로젝트입니다."
    static let safetyNotice = "안전 · 면책: 주행 중에는 화면을 조작하지 마세요. 앱 설치 및 사용 책임은 사용자 본인에게 있습니다."
    static let privacyNotice = "차량 키·카카오 API 키·주소는 외부로 전송되지 않고 이 폰에만 저장돼요."
    static let licenseNotice = "오픈소스 라이선스: TeslaBLEKeyKit (MIT License, © 2024 misakatao) · SwiftProtobuf (Apache License 2.0) · KakaoNaviSDK-iOS (© Kakao Mobility Corp., OSS Notice 포함)"
}
