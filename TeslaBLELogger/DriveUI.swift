import SwiftUI

// MARK: - 시안 공통 테마
//
// 목적지·설정 두 탭이 공유하는 다크 테마.
// 색/간격/컴포넌트만 모아 두고, 화면 로직은 각 뷰 파일에 그대로 둔다.

enum DriveTheme {
    // 배경/카드 (시안의 거의 검정 배경 + 살짝 밝은 카드)
    static let background = Color(red: 0.035, green: 0.039, blue: 0.051)
    static let card = Color(red: 0.086, green: 0.094, blue: 0.113)
    static let cardRaised = Color(red: 0.125, green: 0.137, blue: 0.161)
    static let field = Color(red: 0.106, green: 0.114, blue: 0.133)

    // 포인트 색
    static let blue = Color(red: 0.180, green: 0.427, blue: 0.980)
    static let blueDeep = Color(red: 0.098, green: 0.239, blue: 0.608)
    static let green = Color(red: 0.133, green: 0.780, blue: 0.427)
    static let greenDeep = Color(red: 0.071, green: 0.412, blue: 0.243)
    static let red = Color(red: 0.949, green: 0.282, blue: 0.302)
    static let orange = Color(red: 1.000, green: 0.620, blue: 0.098)

    // 글자
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.56)
    static let textTertiary = Color.white.opacity(0.34)

    static let stroke = Color.white.opacity(0.07)
    static let radius: CGFloat = 18
}

// MARK: - 앱 설정 키

enum DriveSettingsKey {
    /// 앱을 열거나 포그라운드로 올라올 때 VIN이 있으면 알아서 차량에 연결한다.
    /// 단축어(drivelog://start)는 이 설정과 상관없이 항상 연결한다.
    static let autoConnectOnLaunch = "settings.autoConnectOnLaunch"
    /// 경유지 자동 전환 거리(km). 경유지까지 이 거리 안으로 들어오면 다음 목적지를 자동 전송한다.
    /// 기본값 2km, 범위 2~10km.
    static let waypointAutoSwitchKm = "settings.waypointAutoSwitchKm"
    /// 고속도로 경유지 자동 전환 거리(km). 기본값 5km, 범위 2~10km.
    static let highwayWaypointAutoSwitchKm = "settings.highwayWaypointAutoSwitchKm"
    /// 카카오 추천경로 경유지 자동 등록 여부. 새 설치 기준 기본값 true(이미 저장한 값은 그대로).
    static let autoRouteWaypoints = "settings.autoRouteWaypoints"
}

enum DriveSettings {
    /// 앱을 열 때 자동으로 차량에 연결할지. 기본값 true.
    static var autoConnectOnLaunch: Bool {
        UserDefaults.standard.object(forKey: DriveSettingsKey.autoConnectOnLaunch) as? Bool ?? true
    }
    /// 경유지 자동 전환 거리(km). 2~10km로 클램핑해 반환하고, 값이 없으면 2km.
    static var waypointAutoSwitchKm: Double {
        let saved = UserDefaults.standard.object(forKey: DriveSettingsKey.waypointAutoSwitchKm) as? Double
        return min(max(saved ?? 2, 2), 10)
    }
}

// MARK: - 공통 컴포넌트

/// 화면 위쪽 큰 제목 + 한 줄 설명.
struct DriveScreenHeader: View {
    let title: String
    var subtitle: String? = nil

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.system(size: 32, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.system(size: 13))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 카드 묶음 위 작은 회색 섹션 제목.
struct DriveSectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.system(size: 13, weight: .bold))
            .foregroundStyle(DriveTheme.textSecondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 2)
    }
}

/// 둥근 카드. 시안의 회색 카드 묶음.
struct DriveCard<Content: View>: View {
    var spacing: CGFloat = 12
    var padding: CGFloat = 16
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: spacing) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(padding)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: DriveTheme.radius, style: .continuous))
    }
}

struct DriveHairline: View {
    var body: some View {
        Rectangle()
            .fill(DriveTheme.stroke)
            .frame(height: 1)
    }
}

/// 제목/설명 + 오른쪽 상태값 한 줄. (카드 안 구분선과 함께 쓴다)
struct DriveInfoRow<Trailing: View>: View {
    let title: String
    var subtitle: String? = nil
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            trailing
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 제목/설명 + 초록 토글. 시안의 설정 토글 줄.
struct DriveToggleRow: View {
    let title: String
    var subtitle: String? = nil
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(DriveTheme.green)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// 눌러서 펼치는 줄 (제목 + 오른쪽 화살표).
struct DriveDisclosureRow: View {
    let title: String
    var subtitle: String? = nil
    let isExpanded: Bool

    var body: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DriveTheme.textPrimary)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
            }
            Spacer(minLength: 8)
            Image(systemName: "chevron.down")
                .font(.system(size: 12, weight: .bold))
                .foregroundStyle(DriveTheme.textTertiary)
                .rotationEffect(.degrees(isExpanded ? 180 : 0))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .contentShape(Rectangle())
    }
}

/// 카드 안 강조 버튼 (파랑/초록/빨강).
struct DrivePrimaryButton: View {
    let title: String
    var tint: Color = DriveTheme.blue
    var enabled: Bool = true
    var showsProgress: Bool = false
    /// 활성(탭 가능)이지만 흐리게 보여 줄 때. 차량 미연결처럼 탭하면 안내를 띄울 버튼에 쓴다(0.7.179).
    var dimmed: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                if showsProgress {
                    ProgressView()
                        .progressViewStyle(.circular)
                        .tint(.white)
                }
                Text(title)
                    .font(.system(size: 17, weight: .heavy))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .foregroundStyle(.white)
            }
            .frame(maxWidth: .infinity, minHeight: 52)
            .background(tint)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .opacity(enabled || showsProgress ? (dimmed ? 0.45 : 1) : 0.45)
    }
}

/// 카드 안 보조 버튼 (회색). 강조 버튼 옆에 나란히 둔다(0.7.121).
struct DriveSecondaryButton: View {
    let title: String
    /// 활성(탭 가능)이지만 흐리게 보여 줄 때(차량 미연결 — 탭하면 안내). 0.7.179.
    var dimmed: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 17, weight: .heavy))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .foregroundStyle(DriveTheme.textPrimary)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(DriveTheme.cardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .opacity(dimmed ? 0.45 : 1)
    }
}

/// 글자만 있는 작은 버튼 줄.
struct DriveTextButton: View {
    let title: String
    var tint: Color = DriveTheme.blue
    var enabled: Bool = true
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(enabled ? tint : DriveTheme.textTertiary)
                .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
    }
}

/// 다크 입력칸 스타일.
struct DriveFieldStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .font(.system(size: 15))
            .foregroundStyle(DriveTheme.textPrimary)
            .tint(DriveTheme.blue)
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(DriveTheme.field)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
}

extension View {
    func driveField() -> some View {
        modifier(DriveFieldStyle())
    }
}
