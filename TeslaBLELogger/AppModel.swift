import Foundation
import Combine
import CoreLocation

@MainActor
final class AppModel: ObservableObject {
    @Published var vin: String = ""
    @Published var vehicleName: String = "모델Y"
    @Published var batteryCapacityText: String = ""
    @Published var statusText: String = "대기 중"
    /// 선택된 탭(웨이포인트: 0 목적지 · 1 설정).
    @Published var selectedTab: Int = 0 {
        didSet {
            guard oldValue != selectedTab else { return }
            refreshLocationUsage()
        }
    }
    @Published var isLogging = false
    @Published var isRecordingTrip = false
    /// 진행 중인 구간의 실시간 거리·시간. 구간이 확정되기 전에도 주행 화면의
    /// '이번 구간'·'주행 시간'이 채워지도록 샘플마다 갱신한다.
    @Published var activeTripDistanceKm: Double = 0
    @Published var activeTripDurationSeconds: Double = 0
    /// 진행 중인 구간의 실시간 평균 전비(Wh/km). 거리가 짧거나 power가 없으면 nil.
    @Published var activeTripAverageWhPerKm: Double?
    @Published var lastSample: VehicleSample?
    /// BLE 샘플이 최근(12초 이내)에 들어왔는지. 상단 '연결됨' 배지와 PiP 주행 판단에 쓴다.
    /// 샘플 수신 때와 1초 타이머에서 갱신한다.
    @Published private(set) var isBLESampleFresh = false
    /// 주행 연속 판정(0.7.125). BLE 샘플이 12초 넘게 공백이어도 차가 계속 달리고 있다고
    /// 볼 수 있으면(기록 중 + 직전 기어 D/R/N + 공백 5분 미만 또는 최근 30초 안 폰 GPS >= 8 km/h)
    /// true를 유지해 계기판 속도·기어·단속 안내·잠금화면을 끊지 않는다.
    /// 샘플이 신선하면 항상 true다. 상단 상태바의 '연결 대기 중'은
    /// isBLESampleFresh(엄격한 12초 기준)를 따로 본다.
    @Published private(set) var isDrivingContinuity = false
    /// 차량 정보 줄(배터리·주행가능·도착 예상, 이번 구간·주행 시간·누적거리) 표시 여부(0.7.149).
    /// 탑승 직후 기어가 '-'/P이고 BLE 폴링 공백이 12초를 넘겨도(주행 연속 판정 전)
    /// 값이 '-'로 깜빡이지 않도록, 주행 연속이거나 최근 120초 안 샘플이 있고
    /// 서비스가 아직 연결 상태면 true를 유지한다. 진짜 하차·종료 후에만 false.
    @Published private(set) var hasVehicleInfoVisible = false
    private static let sampleFreshSeconds: TimeInterval = 12
    /// 0.7.149: 주행 연속이 아니어도 샘플 후 이 시간(초)까지는 차량 정보를 유지한다.
    private static let vehicleInfoGraceSeconds: TimeInterval = 120
    /// BLE 공백이 이 시간(초) 미만이면 도보 속도여도 주행 연속으로 본다(0.7.125).
    /// 0.7.148: 긴 신호대기 등 주행 중 BLE 공백이 30초를 넘겨도 끊기지 않게
    /// 30초 → 5분(300초)으로 늘렸다.
    private static let drivingGapMaxSeconds: TimeInterval = 300
    /// 이 속도(km/h) 이상이면 공백 5분이 지나도 자동차 주행 중으로 본다(0.7.125).
    /// (최근 30초 안의 폰 GPS 위치가 남아 있을 때만)
    private static let phoneDrivingSpeedKmh: Double = 8
    /// 폰 GPS 최신 위치. BLE 샘플이 멈춰도 경로안내·지도 현위치가 이어지게 화면이 본다.
    @Published var lastPhoneLocation: CLLocation?
    @Published var legs: [TripLeg] = [] {
        didSet { cachedLegsDescending = nil }
    }
    @Published var pairAsOwner = false
    @Published var kakaoKey: String = "" {
        didSet {
            guard oldValue != kakaoKey else { return }
            scheduleKeychainSave(kakaoKey, account: "kakao-rest-key")
        }
    }
    /// 카카오내비 KNSDK 초기화용 네이티브 앱 키 (REST 키와 다름, 같은 카카오 앱에서 발급)
    @Published var kakaoNativeKey: String = "" {
        didSet {
            guard oldValue != kakaoNativeKey else { return }
            scheduleKeychainSave(kakaoNativeKey, account: "kakao-native-key")
        }
    }
    @Published var isSendingDestination = false
    @Published var destinationStatus = ""
    @Published var sendRecords: [SendRecord] = [] {
        didSet {
            cachedSendRecordsDescending = nil
            cachedRecentSendRecords = nil
            cachedLatestSendRecord = nil
        }
    }
    /// 정렬 캐시. 렌더·샘플마다 전체 정렬하지 않도록 sendRecords/legs가 바뀔 때만 비운다.
    private var cachedSendRecordsDescending: [SendRecord]?
    private var cachedRecentSendRecords: [SendRecord]?
    /// 바깥 nil = 미계산, 안쪽 nil = 기록 없음.
    private var cachedLatestSendRecord: SendRecord??
    private var cachedLegsDescending: [TripLeg]?
    /// 이번 앱 실행(AppModel 인스턴스 생애) 중에 사용자가 실제로 목적지를 전송했거나
    /// 내비 모드에서 목적지·경유지를 고른 그룹 ID. 메모리 전용(UserDefaults 저장 안 함)이라
    /// 앱을 다시 켜면 빈 집합으로 시작한다. Dashboard가 차량 BLE 연결 전에 지난 실행의
    /// 옛 전송 기록을 목적지 배너로 자동 복구하지 않게 하는 데 쓴다(0.7.126).
    private(set) var sessionSentGroupIds: Set<UUID> = []
    @Published var homeName: String = "집" { didSet { saveSetting(homeName, "homeName") } }
    @Published var homeAddress: String = "" { didSet { saveSetting(homeAddress, "homeAddress") } }
    @Published var homeLatitudeText: String = "" { didSet { saveSetting(homeLatitudeText, "homeLatitude") } }
    @Published var homeLongitudeText: String = "" { didSet { saveSetting(homeLongitudeText, "homeLongitude") } }
    @Published var companyName: String = "회사" { didSet { saveSetting(companyName, "companyName") } }
    @Published var companyAddress: String = "" { didSet { saveSetting(companyAddress, "companyAddress") } }
    @Published var companyLatitudeText: String = "" { didSet { saveSetting(companyLatitudeText, "companyLatitude") } }
    @Published var companyLongitudeText: String = "" { didSet { saveSetting(companyLongitudeText, "companyLongitude") } }
    @Published var activeRouteText = ""

    /// 사용자가 방금 '기록 중지'를 눌렀을 때, 이 시간 동안은 자동 시작을 건너뛰다.
    /// (앱이 강제 종료되면 초기화되는 메모리 값이라 충분하다.)
    private var autoStartSuppressedUntil: Date?
    private static let autoStartSuppression: TimeInterval = 10 * 60

    /// 글자마다 UserDefaults/Keychain에 쓰지 않도록 키별로 0.5초 디바운스한다.
    /// 메모리 값은 즉시 바뀌므로 화면·전송 동작에는 영향이 없고, 저장만 늦어진다.
    private var pendingSettingSaves: [String: Task<Void, Never>] = [:]
    private var pendingKeychainSaves: [String: Task<Void, Never>] = [:]

    private func saveSetting(_ value: String, _ key: String) {
        pendingSettingSaves[key]?.cancel()
        pendingSettingSaves[key] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.pendingSettingSaves[key] = nil
            guard UserDefaults.standard.string(forKey: key) != value else { return }
            UserDefaults.standard.set(value, forKey: key)
        }
    }

    private func scheduleKeychainSave(_ value: String, account: String) {
        pendingKeychainSaves[account]?.cancel()
        pendingKeychainSaves[account] = nil
        // 비운 경우는 옛 키가 남지 않도록 즉시 지운다.
        if value.isEmpty {
            KeychainStore.delete(account: account)
            return
        }
        pendingKeychainSaves[account] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.pendingKeychainSaves[account] = nil
            let data = Data(value.utf8)
            guard KeychainStore.load(account: account) != data else { return }
            KeychainStore.save(data, account: account)
        }
    }

    // 진행 중 경로 상태. 경유지 자동 전환 거리(기본 2km, 설정 2~10km)에 쓴다.
    // 앱이 재시작돼도 자동 전환이 이어지도록 UserDefaults에 저장한다.
    // (기존에는 메모리 값이라 앱을 다시 열면 경로가 사라져 자동 전환이 안 됐다.)
    private var routeStops: [StopDraft] = []
    private var routeIndex = 0
    private var routePurpose: TripPurpose = .business
    private var routeAutoSwitch = true
    /// 경로 시작 시 설정한 자동 전환 거리(m). 기본 2km.
    private var routeAutoSwitchMeters: Double = 2000
    private var routeGroupId = UUID()
    /// 현재 정차지 전송이 성공했는지. 실패하면 자동 재시도하고,
    /// 성공 전에는 다음 목적지로 넘어가지 않는다.
    private var routeCurrentSent = false
    /// 전송 세대. 새 경로를 보내거나 취소하면 올라가서, 늦게 끝난 옛 전송
    /// (경유지 재시도 등)이 새 목적지 기록·상태를 덮지 못하게 한다.
    private var routeGeneration = 0
    private var lastRouteSendAttemptAt: Date?
    private var lastAutoSwitchDiagLogAt: Date?
    var hasActiveRoute: Bool { !routeStops.isEmpty && routeIndex < routeStops.count - 1 }

    /// 경유지 자동 전환이 꺼진 '일괄 전송' 모드인가(0.7.111).
    /// 경유지+최종 목적지를 한 번의 BLE(field 90)로 보내고, 도착하면 차량 재전송 없이
    /// 앱 안내(routeIndex)만 다음 정차지로 넘긴다. 경유지가 없으면 단일 전송과 같아 false.
    var isBatchRoute: Bool { routeStops.count > 1 && !routeAutoSwitch }
    /// 진행 중 경로가 일괄 전송 모드인지(화면 버튼·문구용).
    var activeRouteIsBatch: Bool { hasActiveRoute && !routeAutoSwitch }
    /// 일괄 전송 모드에서 현재 정차지에 이 거리(m) 이내로 들어오면 다음 정차지로 앱 안내를 넘긴다.
    private static let batchWaypointArrivalMeters: Double = 150

    /// PiP 자동 표시 기준이 되는 '설정된 경로' — 경유 경로 진행 중, 전송 재시도 중,
    /// 앱 길안내(경로)가 살아 있음, 또는 목적지 전송 직후 길찾기 준비 중이면 true.
    /// 경로가 없으면 주행 중이어도 PiP를 띄우지 않는다.
    var hasActivePiPRoute: Bool {
        if hasActiveRoute || isSendingDestination { return true }
        if !routeStops.isEmpty && !routeCurrentSent { return true }
        if RouteGuideService.shared.guide != nil { return true }
        if let latest = latestSendRecord,
           Date().timeIntervalSince(latest.sentAt) < 60 { return true }
        return false
    }

    /// 경로 유무를 PiPManager에 반영한다(주행 중 경로가 생기면 무장, 없어지면 즉시 내림).
    private func syncPiPRouteActive() {
        PiPManager.shared.updateRouteActive(hasActivePiPRoute)
    }

    /// 1초 타이머용 폰 GPS 속도(m/s). 최근 30초 안의 유효한 위치가 없으면 nil.
    private func currentPhoneSpeedMps(now: Date = Date()) -> Double? {
        guard let location = lastPhoneLocation,
              now.timeIntervalSince(location.timestamp) < 30,
              location.speed >= 0 else { return nil }
        return location.speed
    }

    /// BLE 샘플 신선도(최근 12초 이내 수신)와 주행 연속 상태를 갱신한다.
    /// 1초 타이머와 샘플 수신 때마다 불리므로, 공백 중 폰 GPS 속도가 바뀌면
    /// 다음 틱에 바로 하차/주행 연속 상태가 전환된다(0.7.125).
    private func refreshSampleFreshness(now: Date = Date()) {
        let fresh = lastSampleAt.map { now.timeIntervalSince($0) < Self.sampleFreshSeconds } ?? false
        let continuity = isDrivingContinuityNow(fresh: fresh, now: now)
        setBLESampleFresh(fresh, continuity: continuity)
        refreshVehicleInfoVisibility(continuity: continuity, now: now)
    }

    /// 0.7.149: 배터리·주행가능·이번 구간·주행 시간·누적거리 표시 여부를 갱신한다.
    /// - 주행 연속(isDrivingContinuity)이면 true.
    /// - 아니어도 기록 중이고 마지막 샘플이 있으며, 서비스가 아직 연결 상태이거나
    ///   마지막 샘플 후 120초 이내면 true(탑승 직후 기어 '-'/P·짧은 BLE 공백에서 값 유지).
    /// - 그 밖(하차·기록 중지·120초 이상 공백)은 false로 비운다.
    private func refreshVehicleInfoVisibility(continuity: Bool, now: Date = Date()) {
        let visible: Bool
        if continuity {
            visible = true
        } else if isLogging, lastSample != nil, let lastAt = lastSampleAt {
            visible = service.status == .connected
                || now.timeIntervalSince(lastAt) < Self.vehicleInfoGraceSeconds
        } else {
            visible = false
        }
        if hasVehicleInfoVisible != visible { hasVehicleInfoVisible = visible }
    }

    /// 이 순간을 '차량 연결 상태'로 간주할지(0.7.125).
    /// - 샘플이 신선하면 정상 연결 상태.
    /// - 공백이어도 기록 중이고 직전 유효 기어가 D/R/N이며
    ///   (BLE 공백 5분 미만 또는 최근 30초 이내 폰 GPS 속도 >= 8 km/h)이면
    ///   주행 중 일시 공백·재연결 구간으로 본다.
    /// - 직전 기어 P · 기록 중 아님 · 공백 5분 이상 + 도보/정차 속도면 하차 상태(false).
    private func isDrivingContinuityNow(fresh: Bool, now: Date) -> Bool {
        if fresh { return true }
        guard isLogging, let lastAt = lastSampleAt,
              let gear = lastSample?.gear,
              gear == .drive || gear == .reverse || gear == .neutral else { return false }
        if now.timeIntervalSince(lastAt) < Self.drivingGapMaxSeconds { return true }
        if let speedMps = currentPhoneSpeedMps(now: now),
           speedMps * 3.6 >= Self.phoneDrivingSpeedKmh { return true }
        return false
    }

    /// BLE 연결 상태가 바뀌면 속도 표시·단속 안내·PiP·잠금화면을 함께 맞춘다(0.7.120).
    /// 끊기면('연결 대기 중') 폰 GPS로 걸어 다녀도 계기판 속도('-')·단속 안내·경고음·배지·
    /// 잠금화면/PiP 단속 표시를 멈추고, 차에 다시 타서 샘플이 들어오면 자동으로 재개한다.
    /// 주행 중 일시 공백(0.7.125)에는 isDrivingContinuity를 true로 유지해 속도·기어·
    /// 단속 안내·잠금화면 Live Activity를 끊지 않는다. 반대로 하차 판정으로 false가 될 때만
    /// 단속·제한속도·Live Activity를 정리한다.
    private func setBLESampleFresh(_ fresh: Bool, continuity: Bool) {
        let freshChanged = isBLESampleFresh != fresh
        let continuityChanged = isDrivingContinuity != continuity
        guard freshChanged || continuityChanged else { return }
        if freshChanged { isBLESampleFresh = fresh }
        if continuityChanged {
            isDrivingContinuity = continuity
            DriveLiveState.shared.updateVehicleConnected(continuity)
            KakaoSafetyService.shared.setVehicleConnected(continuity)
        }
        refreshLocationUsage()
        guard continuityChanged, !continuity else { return }
        // 연결 대기 중(하차): 과속 경고(깜빡임·경고음)도 바로 끈다(0.7.135).
        OverSpeedWarning.shared.reset()
        // 연결 대기 중(하차): OSM 단속·도로 제한속도도 비우고, 잠금화면 단속 배지도 바로 지운다.
        SpeedCameraService.shared.suspendForDisconnect()
        SpeedLimitService.shared.clear()
        #if canImport(ActivityKit)
        // BLE가 끊기면('연결 대기 중') lastSample 유무와 무관하게 잠금화면 Live Activity
        // (옛 목적지·주행 카드)를 OS 목록까지 즉시 정리한다(0.7.122).
        LiveActivityManager.shared.end(reason: "BLE 연결 끊김")
        #endif
    }

    private struct PersistedRoute: Codable {
        var stops: [StopDraft]
        var index: Int
        var purpose: TripPurpose
        var autoSwitch: Bool
        /// 자동 전환 거리(km). 구버전 저장값에는 없을 수 있어 옵셔널(기본 2km).
        var autoSwitchKm: Double?
        var groupId: UUID
        var currentSent: Bool
        var savedAt: Date
    }
    private static let routeStateKey = "activeRouteState"

    private func saveRouteState() {
        guard !routeStops.isEmpty else {
            UserDefaults.standard.removeObject(forKey: Self.routeStateKey)
            return
        }
        let state = PersistedRoute(stops: routeStops, index: routeIndex,
                                   purpose: routePurpose, autoSwitch: routeAutoSwitch,
                                   autoSwitchKm: routeAutoSwitchMeters / 1000,
                                   groupId: routeGroupId, currentSent: routeCurrentSent,
                                   savedAt: Date())
        if let data = try? JSONEncoder().encode(state) {
            UserDefaults.standard.set(data, forKey: Self.routeStateKey)
        }
    }

    private func restoreRouteState() {
        guard let data = UserDefaults.standard.data(forKey: Self.routeStateKey),
              let state = try? JSONDecoder().decode(PersistedRoute.self, from: data),
              !state.stops.isEmpty, state.index < state.stops.count,
              Date().timeIntervalSince(state.savedAt) < 24 * 3600 else { return }
        // 도착 확정·안내 종료된 그룹의 저장 경로는 복원하지 않는다.
        // (집 도착 뒤 앱을 다시 열면 옛 경유지가 안내 대기 중으로 되살아나던 문제)
        // 단, 경유지 도착 래치만으로는 최종 목적지 자동 전환을 막지 않도록
        // 마지막 정차지인 경우에만 버린다. 안내 종료는 사용자가 끝낸 것이라 무조건 버린다.
        let defaults = UserDefaults.standard
        let arrivedGroup = defaults.string(forKey: "guidanceArrivedGroupId") ?? ""
        let endedGroup = defaults.string(forKey: "guidanceEndedGroupId") ?? ""
        if endedGroup == state.groupId.uuidString
            || (arrivedGroup == state.groupId.uuidString && state.index >= state.stops.count - 1) {
            defaults.removeObject(forKey: Self.routeStateKey)
            appendLog("진단: 도착·종료된 저장 경유 경로 버림")
            return
        }
        routeStops = state.stops
        routeIndex = state.index
        routePurpose = state.purpose
        routeAutoSwitch = state.autoSwitch
        routeAutoSwitchMeters = (state.autoSwitchKm ?? 2) * 1000
        routeGroupId = state.groupId
        routeCurrentSent = state.currentSent
        updateActiveRouteText()
        startLocationForDestination()
        startLiveTicker()
        syncPiPRouteActive()
        appendLog("진단: 저장된 경유 경로 복원 · \(routeIndex + 1)/\(routeStops.count) · 자동전환=\(routeAutoSwitch) · 현재전송됨=\(routeCurrentSent)")
        if let location = locationManager.lastLocation {
            checkAutoSwitch(location: location, source: "복원")
        }
    }

    /// 이름·주소가 모두 비었거나 좌표가 0,0인 목적지는 보내지 않는다.
    /// 그대로 보내면 차가 주소를 다시 검색해 A·B·C·D 후보 목록을 띄운다.
    private func isSendable(_ place: DestinationPlace) -> Bool {
        let name = place.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = place.address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !(name.isEmpty && address.isEmpty) else { return false }
        return place.latitude != 0 || place.longitude != 0
    }

    let service = TeslaBLEService()
    let recorder = TripRecorder()
    let locationManager = LocationManager()
    let logStore = LogStore()
    let logbook = LogbookStore()
    let driveSync = GoogleDriveSync()
    /// 진단 로그가 하나라도 있는지. 설정 화면의 '진단 로그 공유/지우기' 활성화에 쓴다.
    /// 0.7.139: 로그 한 줄마다 logText 전체를 @Published로 전파하지 않고 이 Bool만 바꾼다.
    @Published private(set) var hasLogs = false
    /// 실제로 로그를 보거나 내보낼 때만 `refreshLogText()`·`makeLogFile()`로 채운다.
    private(set) var logText: String = ""

    private var backupQueue: Task<Void, Never>?
    private var liveTickerTask: Task<Void, Never>?
    /// 앱이 앞에 떠 있는지(scenePhase != .background). 위치 프로필 계산에 쓴다(0.7.144).
    private var appInForeground = true
    private var lastSampleStaleLogAt: Date?
    private var lastSampleAt: Date?
    private var lastLaunchBackupAt: Date?

    init() {
        vin = service.savedVIN ?? ""
        if let data = KeychainStore.load(account: "kakao-rest-key") {
            kakaoKey = String(data: data, encoding: .utf8) ?? ""
        }
        if let data = KeychainStore.load(account: "kakao-native-key") {
            kakaoNativeKey = String(data: data, encoding: .utf8) ?? ""
        }
        legs = recorder.legs
        recorder.vehicleName = vehicleName

        // 웨이포인트 화면(목적지·설정)은 logbook/driveSync를 읽지 않으므로
        // 그쪽 objectWillChange를 이 모델로 전파하지 않는다(불필요한 재렌더 방지).
        recorder.onLog = { [weak self] message in self?.appendLog(message) }
        KakaoSafetyService.shared.onLog = { [weak self] message in self?.appendLog(message) }
        SpeedCameraService.shared.onLog = { [weak self] message in self?.appendLog(message) }
        RouteGuideService.shared.onLog = { [weak self] message in self?.appendLog(message) }
        // 분류·수정·확정·삭제 즉시 해당 월 백업.
        logbook.onMutate = { [weak self] dateKey in
            self?.backupAfterEdit(dateKey: dateKey)
        }

        service.onStatusChange = { [weak self] status in
            guard let self else { return }
            let text: String
            switch status {
            case .idle: text = "대기 중"
            case .connecting: text = "차량 연결 중..."
            case .pairing: text = "페어링 요청 중... 차량 화면에서 카드키를 대고 승인하세요"
            case .connected: text = "연결됨, 기록 중"
            case .paired: text = "키 등록 완료. 상태 탭에서 기록 시작을 누르세요"
            case .info(let message): text = message
            case .failed(let message): text = message
            }
            // 같은 문구 재대입으로 @Published 전파(재렌더)가 일어나지 않게 막는다.
            if self.statusText != text { self.statusText = text }
        }
        service.onSample = { [weak self] sample in
            guard let self else { return }
            // 늦게 도착한 옛 샘플이 최신 화면·구간 값을 되돌리지 않게 버린다.
            // 누적거리는 뒤로 갈 수 없으므로, 눈에 띄게 줄어든 샘플도 옛 응답으로 본다.
            if let last = self.lastSample {
                let outOfOrder = sample.date <= last.date
                let odometerRegressed = (sample.odometerKm ?? .infinity) < (last.odometerKm ?? -.infinity) - 0.05
                if outOfOrder || odometerRegressed {
                    if self.lastSampleStaleLogAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                        self.lastSampleStaleLogAt = Date()
                        self.appendLog("진단: 옛 BLE 샘플 버림 · 순서역행=\(outOfOrder) 누적거리역행=\(odometerRegressed)")
                    }
                    return
                }
            }
            if let last = self.lastSampleAt {
                let gap = sample.date.timeIntervalSince(last)
                if gap > 10 {
                    self.appendLog("진단: BLE 샘플 공백 \(Int(gap))초 후 재개 (기어 \(sample.gear.label))")
                }
            }
            self.lastSampleAt = sample.date
            self.refreshSampleFreshness(now: Date())
            var sample = sample
            // 위치는 폰 GPS를 우선한다. 차량 BLE locationState는 주행 중 15초에 한 번만
            // 새로 읽으므로 그대로 쓰면 위치가 최대 15초 낡아, 단속카메라 안내와 경로
            // 안내가 15초마다 뚝뚝 끊긴다. 폰 GPS(10m 단위, 기준 0.6초)가 살아 있으면
            // 그 좌표로 덮어쓰고, 폰 GPS가 없거나 오래/부정확할 때만 차량 위치를 쓴다.
            let phone = self.locationManager.lastLocation
            let phoneFresh = phone.map { sample.date.timeIntervalSince($0.timestamp) < 20 } ?? false
            let phoneAccurate = phone.map { $0.horizontalAccuracy >= 0 && $0.horizontalAccuracy <= 100 } ?? false
            if let phone, phoneFresh, phoneAccurate {
                sample.latitude = phone.coordinate.latitude
                sample.longitude = phone.coordinate.longitude
            } else if sample.latitude == nil, let phone {
                // 차량 위치도 이번 턴에 못 받았으면, 정확도가 낮더라도 폰 GPS로 채운다.
                sample.latitude = phone.coordinate.latitude
                sample.longitude = phone.coordinate.longitude
            }
            // 표시 보장 2중 캐시: 서비스 캐시를 우회한 샘플(재연결 직후 등)이 와도
            // 직전 기어·누적거리를 유지해 화면에서 사라지지 않게 한다.
            if sample.gear == .unknown, let lastGear = self.lastSample?.gear {
                sample.gear = lastGear
            }
            if sample.odometerKm == nil {
                sample.odometerKm = self.lastSample?.odometerKm
            }
            // 배터리·주행가능 값이 빠진 샘플(chargeState 누락 등)이 와도 직전 유효값을 유지해
            // 계기판 배터리·주행가능이 '-'로 깜빡이지 않게 한다(0.7.111).
            if sample.batteryPercent == nil {
                sample.batteryPercent = self.lastSample?.batteryPercent
            }
            if sample.rangeKm == nil {
                sample.rangeKm = self.lastSample?.rangeKm
            }
            let wasDrivingGear = self.lastSample?.gear.isDriving ?? false
            self.lastSample = sample
            // 기어가 P → D/R로 바뀐 순간(또는 그 반대) 위치 정밀도 프로필을 바로 맞춘다(0.7.144).
            if sample.gear.isDriving != wasDrivingGear { self.refreshLocationUsage() }
            // 화면 밖 표시(PiP)용 공유 상태와 단속·제한속도 서비스를 여기서 구동한다.
            // 대시보드 뷰가 떠 있지 않거나 앱이 백그라운드여도 갱신이 이어진다.
            DriveLiveState.shared.updateVehicleSpeed(sample.speedKmh)
            if let lat = sample.latitude, let lon = sample.longitude {
                KakaoSafetyService.shared.startIfNeeded(nativeKey: self.kakaoNativeKey)
                SpeedLimitService.shared.update(lat: lat, lon: lon)
                SpeedCameraService.shared.update(
                    lat: lat, lon: lon,
                    // 단속 판정도 화면·PiP와 같이 GPS 우선 속도를 쓴다.
                    speedKmh: DriveLiveState.shared.displaySpeedKmh ?? sample.speedKmh,
                    roadLimitKmh: SpeedLimitService.shared.limitKmh)
            }
            // 과속 깜빡임·경고음 단일 판정(설정 퍼센트)을 샘플마다 맞춘다(0.7.135).
            self.updateOverSpeedWarning(sampleSpeedKmh: sample.speedKmh)
            if let leg = self.recorder.handle(sample) {
                self.legs = self.recorder.legs
                self.handleFinalizedLeg(leg)
            }
            self.refreshRecordingState()
            self.refreshActiveTrip()
            // 폰 위치 콜백이 백그라운드에서 멈춰도 BLE 샘플 위치로 자동 전환을 판정한다.
            if let lat = sample.latitude, let lon = sample.longitude {
                self.checkAutoSwitch(
                    location: CLLocation(latitude: lat, longitude: lon), source: "BLE샘플")
            }
            // PiP 왼쪽 기어 배지·하단 정보 바(배터리/이번 구간)에 쓸 공유 상태.
            DriveLiveState.shared.updateGear(sample.gear)
            DriveLiveState.shared.updateBattery(sample.batteryPercent)
            DriveLiveState.shared.updateActiveTripDistance(
                self.isRecordingTrip ? self.activeTripDistanceKm : nil)
            // PiP 자동 표시는 주행 중이고 설정된 경로가 있을 때만: 경로 유무를 먼저 반영하고
            // 주행 상태(기어 D·R 또는 구간 기록 중)를 갱신한다.
            self.syncPiPRouteActive()
            PiPManager.shared.updateDriving(sample.gear.isDriving || self.recorder.isRecording)
            #if canImport(ActivityKit)
            // 잠금화면 표시에도 실제 안내·단속 상태를 넘긴다(0.7.119).
            // 전에는 guide·camera를 늘 nil로 넘겨서, 대시보드 화면이 아닐 때는 단속이 끝나도
            // 잠금화면에 마지막 단속 배지가 남았다(이제 camera nil이면 목적지 유무와 무관하게 비운다).
            // BLE 미연결('연결 대기 중')이면 잠금화면에도 단속 표시를 넘기지 않는다(0.7.120).
            // 주행 중 일시 공백(0.7.125)에는 isDrivingContinuity로 계속 넘긴다.
            var liveCamera: CameraAlert? = DriveSettings.cameraAlerts && self.isDrivingContinuity
                ? (KakaoSafetyService.shared.alert ?? SpeedCameraService.shared.alert)
                : nil
            // 잠금화면 과속 표시도 SDK 판정(onViolation)이 아니라 설정 퍼센트
            // 단일 판정을 따른다(0.7.135).
            liveCamera?.isOverSpeed = OverSpeedWarning.shared.isActive
            LiveActivityManager.shared.update(sample: sample,
                                              speedLimit: SpeedLimitService.shared.limitKmh,
                                              guide: RouteGuideService.shared.guide,
                                              camera: liveCamera)
            #endif
        }
        logText = logStore.text
        hasLogs = !logStore.isEmpty
        service.onLog = { [weak self] message in
            self?.appendLog(message)
        }
        #if canImport(ActivityKit)
        LiveActivityManager.shared.onLog = { [weak self] message in
            self?.appendLog(message)
        }
        // 이전 실행(앱 재시작)에서 OS에 남은 좀비 Live Activity(옛 목적지·주행 카드)를 정리한다(0.7.122).
        LiveActivityManager.shared.end(reason: "앱 재시작 초기화")
        #endif
        #if canImport(CallKit)
        // 통화 중 내비 음성 안내를 쉬게 하려고 앱을 열 때부터 통화를 감시한다.
        _ = CallObserver.shared
        #endif
        homeName = UserDefaults.standard.string(forKey: "homeName") ?? homeName
        homeAddress = UserDefaults.standard.string(forKey: "homeAddress") ?? ""
        homeLatitudeText = UserDefaults.standard.string(forKey: "homeLatitude") ?? ""
        homeLongitudeText = UserDefaults.standard.string(forKey: "homeLongitude") ?? ""
        companyName = UserDefaults.standard.string(forKey: "companyName") ?? companyName
        companyAddress = UserDefaults.standard.string(forKey: "companyAddress") ?? ""
        companyLatitudeText = UserDefaults.standard.string(forKey: "companyLatitude") ?? ""
        companyLongitudeText = UserDefaults.standard.string(forKey: "companyLongitude") ?? ""
        sendRecords = Self.loadSendRecords()
        locationManager.onLocation = { [weak self] location in
            Task { @MainActor in
                guard let self else { return }
                self.lastPhoneLocation = location
                DriveLiveState.shared.updateGPSSpeed(
                    metersPerSecond: location.speed,
                    horizontalAccuracy: location.horizontalAccuracy,
                    speedAccuracy: location.speedAccuracy)
                // BLE 샘플이 멈춰도 이번 구간 거리·단속 안내가 폰 GPS로 이어지게 한다.
                self.recorder.accumulatePhoneLocation(location)
                self.refreshRecordingState()
                self.refreshActiveTrip()
                if self.isRecordingTrip {
                    DriveLiveState.shared.updateActiveTripDistance(self.activeTripDistanceKm)
                }
                if location.horizontalAccuracy >= 0, location.horizontalAccuracy <= 100 {
                    // 단속 음성 필터(경로선 이탈 판정)가 KNSDK 현위치(KATEC)와 짝지어 쓸 폰 GPS 좌표.
                    ActiveRouteSafetyFilter.shared.updatePosition(
                        lat: location.coordinate.latitude, lon: location.coordinate.longitude)
                    // BLE 미연결('연결 대기 중')에는 걸어 다니는 폰 GPS로 단속 안내를 구동하지 않는다(0.7.120).
                    // 주행 중 일시 공백(0.7.125)에는 isDrivingContinuity로 단속 안내를 유지한다.
                    // 사용자가 직접 연 내비 모드(KNNaviView)는 SDK 안내를 유지한다.
                    if self.isDrivingContinuity || KakaoSafetyService.shared.isNaviModeActive {
                        KakaoSafetyService.shared.startIfNeeded(nativeKey: self.kakaoNativeKey)
                    }
                    if self.isDrivingContinuity {
                        SpeedLimitService.shared.update(lat: location.coordinate.latitude,
                                                        lon: location.coordinate.longitude)
                        SpeedCameraService.shared.update(
                            lat: location.coordinate.latitude, lon: location.coordinate.longitude,
                            speedKmh: DriveLiveState.shared.displaySpeedKmh,
                            roadLimitKmh: SpeedLimitService.shared.limitKmh)
                        // GPS 속도가 바뀐 순간에도 판정이 바로 따라가게 한다(0.7.135).
                        self.updateOverSpeedWarning()
                    }
                }
                self.checkAutoSwitch(location: location, source: "폰GPS")
            }
        }
        vehicleName = UserDefaults.standard.string(forKey: "vehicleName") ?? vehicleName
        batteryCapacityText = UserDefaults.standard.string(forKey: "batteryCapacity") ?? ""
        recorder.vehicleName = vehicleName
        restoreRouteState()
        // 기록 자동 시작은 autoStartLogging()이 맡는다(설정 토글·방금 중지한 경우를 반영).
    }

    /// 과속 경고 단일 판정(0.7.135): 깜빡임과 경고음이 같은 기준을 쓴다.
    /// 기준은 사용자가 설정한 퍼센트 하나뿐이다. 단속 카메라(카카오 우선, 없으면 OSM)가
    /// 잡힌 상태에서 표시 속도 >= 제한속도 × (1 + 설정 퍼센트)이면 경고가 켜지고,
    /// 켜지는 순간 앱 비프가 울리며 켜져 있는 동안 반복된다.
    /// BLE 샘플(주행 중 0.2초)과 폰 GPS 콜백 양쪽에서 불러 판정이 늦지 않게 한다.
    private func updateOverSpeedWarning(sampleSpeedKmh: Double? = nil) {
        guard DriveSettings.cameraAlerts, isDrivingContinuity,
              let camera = KakaoSafetyService.shared.alert ?? SpeedCameraService.shared.alert,
              let limit = camera.limitKmh ?? SpeedLimitService.shared.limitKmh,
              let speed = DriveLiveState.shared.displaySpeedKmh ?? sampleSpeedKmh else {
            OverSpeedWarning.shared.update(active: false, limitKmh: nil)
            return
        }
        let active = speed >= Double(limit) * DriveSettings.overSpeedFactor
        OverSpeedWarning.shared.update(active: active, limitKmh: limit)
    }

    func requestPairing() {
        guard vin.count == 17 else { statusText = "VIN은 17자리여야 합니다"; return }
        service.saveVIN(vin)
        Task { await service.requestPairing(vin: vin, asOwner: pairAsOwner) }
    }

    func toggleLogging() {
        if isLogging {
            stopLogging()
        } else {
            guard vin.count == 17 else { statusText = "VIN은 17자리여야 합니다"; return }
            beginLogging(auto: false)
        }
    }

    /// 앱 시작·포그라운드 복귀·단축어(drivelog://start)에서 부른다.
    /// 설정이 꺼져 있거나 방금 사용자가 '중지'를 누른 직후에는 건너뛴다.
    /// - Parameter forced: 단축어처럼 사용자가 직접 부른 경우에는 설정·중지 억제를 무시한다.
    @discardableResult
    func autoStartLogging(forced: Bool = false) -> Bool {
        // 앱 시작·포그라운드 복귀 때마다 백업부터 시도한다(10분 간격 제한).
        // 구간 확정 때만 돌던 기존 구조에서는 확정 이벤트를 놓치면 백업이 멈췄다.
        backupOnLaunch()
        guard vin.count == 17 else {
            if forced { statusText = "VIN 17자리를 먼저 등록해 주세요" }
            return false
        }
        guard !isLogging else { return false }
        guard forced || DriveSettings.autoConnectOnLaunch else { return false }
        if !forced, let until = autoStartSuppressedUntil, Date() < until { return false }
        beginLogging(auto: true)
        return true
    }

    /// drivelog://start, drivelog:// 같은 주소를 단축어·자동화에서 열었을 때.
    func handleOpenURL(_ url: URL) {
        guard url.scheme?.lowercased() == "drivelog" else { return }
        let host = (url.host ?? "").lowercased()
        let path = url.path.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard host.isEmpty || host == "start" || path == "start" else { return }
        autoStartLogging(forced: true)
    }

    private func beginLogging(auto: Bool) {
        if auto { statusText = "자동으로 연결하는 중..." }
        service.saveVIN(vin)
        UserDefaults.standard.set(vehicleName, forKey: "vehicleName")
        UserDefaults.standard.set(batteryCapacityText, forKey: "batteryCapacity")
        UserDefaults.standard.set(true, forKey: "wasLogging")
        recorder.vehicleName = vehicleName
        recorder.batteryCapacityKwh = Double(batteryCapacityText) ?? 0
        locationManager.requestPermission()
        startLiveTicker()
        service.startLogging(vin: vin)
        isLogging = true
        refreshLocationUsage()
        autoStartSuppressedUntil = nil
    }

    /// 기록 중지. 바로 다시 자동 시작되지 않도록 잠깐 억제한다.
    /// - Parameter suppressAutoStart: 차와 멀어져 자동으로 멈출 때는 false — 돌아와 앱을 열면 다시 연결되게.
    private func stopLogging(suppressAutoStart: Bool = true) {
        liveTickerTask?.cancel()
        liveTickerTask = nil
        service.stopLogging()
        if let leg = recorder.finishCurrentTrip() {
            legs = recorder.legs
            handleFinalizedLeg(leg)
        }
        isRecordingTrip = false
        refreshActiveTrip()
        DriveLiveState.shared.updateActiveTripDistance(nil)
        // 기록을 멈췄으면 자동 PiP도 내린다.
        PiPManager.shared.updateDriving(false)
        syncPiPRouteActive()
        #if canImport(ActivityKit)
        // 기록 중지 시 잠금화면 Live Activity(옛 목적지·주행 카드)도 즉시 정리한다(0.7.122).
        LiveActivityManager.shared.end(reason: "기록 중지")
        #endif
        isLogging = false
        setBLESampleFresh(false, continuity: false)
        refreshVehicleInfoVisibility(continuity: false)
        if hasActiveRoute || (!routeStops.isEmpty && !routeCurrentSent) { startLiveTicker() }
        UserDefaults.standard.set(false, forKey: "wasLogging")
        // 기록 중지 뒤에는 위치 프로필을 다시 계산한다: 백그라운드에서는 멈추고,
        // 앞에 떠 있을 때만 거리 표시용 저정밀도(10m)로 남는다(0.7.144).
        refreshLocationUsage()
        if suppressAutoStart {
            autoStartSuppressedUntil = Date().addingTimeInterval(Self.autoStartSuppression)
        }
    }

    /// BLE 샘플 도착과 무관하게 1초마다 주행 시간·구간 거리를 다시 계산하고,
    /// 샘플이 오래 끊기면 진단 로그를 남긴다(경로안내 멈춤 원인 추적용).
    /// 주차 60초 경과·BLE 공백 60초+정지 상태에서는 새 샘플 없이도 구간을 마감하고,
    /// 차와 120초 이상 멀어졌으면 백그라운드 로깅·카카오 단속 안내를 자동으로 멈춘다.
    private func startLiveTicker() {
        liveTickerTask?.cancel()
        liveTickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, self.isLogging || self.hasActiveRoute
                        || (!self.routeStops.isEmpty && !self.routeCurrentSent) else { continue }
                // 위치 콜백이 끊겨도 1초마다 마지막 폰 위치로 자동 전환을 다시 판정한다.
                if let location = self.lastPhoneLocation,
                   Date().timeIntervalSince(location.timestamp) < 30 {
                    self.checkAutoSwitch(location: location, source: "타이머")
                }
                self.retryUnsentRouteStopIfNeeded()
                // BLE 샘플 신선도(연결 배지)와 PiP용 경로 유무를 1초마다 반영한다.
                self.refreshSampleFreshness()
                self.syncPiPRouteActive()
                // 주행·경로·탭 상태가 바뀌면 위치 정밀도 프로필도 1초 안에 맞춘다(0.7.144).
                self.refreshLocationUsage()
                guard self.isLogging else { continue }

                let now = Date()
                let phoneSpeed = self.currentPhoneSpeedMps(now: now)
                // 주차 60초 경과 또는 BLE 공백 60초 + 폰 GPS 정지/도보이면 새 샘플 없이도 구간 마감.
                if let leg = self.recorder.finishIfParkedOrStale(now: now, phoneSpeedMps: phoneSpeed) {
                    self.legs = self.recorder.legs
                    self.handleFinalizedLeg(leg)
                }
                self.refreshRecordingState()
                self.refreshActiveTrip()
                if self.isRecordingTrip {
                    DriveLiveState.shared.updateActiveTripDistance(self.activeTripDistanceKm)
                } else {
                    DriveLiveState.shared.updateActiveTripDistance(nil)
                }
                // PiP 주행 상태도 신선한 BLE 기어·기록 여부로 다시 맞춘다(끊긴 옛 기어 D로
                // 무한정 '주행 중'을 유지하지 않게). 주행 연속 구간(0.7.125)에는 유지한다.
                let gearDriving = self.isDrivingContinuity
                    && (self.lastSample?.gear.isDriving ?? false)
                PiPManager.shared.updateDriving(gearDriving || self.recorder.isRecording)

                if let last = self.lastSampleAt {
                    let stale = now.timeIntervalSince(last)
                    if stale > 10,
                       self.lastSampleStaleLogAt.map({ now.timeIntervalSince($0) > 30 }) ?? true {
                        self.lastSampleStaleLogAt = now
                        self.appendLog("진단: BLE 샘플 \(Int(stale))초째 없음 · 폰 GPS로 안내/구간 갱신 중 · 기록중=\(self.recorder.isRecording)")
                    }
                    // 차와 완전히 멀어짐: 120초 이상 BLE 샘플 없음 + 구간 기록 끝 + 경로 없음 +
                    // 주행 속도 없음. 이때만 백그라운드 로깅과 카카오 단속 안내를 자동 종료한다.
                    if stale >= 120, !self.recorder.isRecording,
                       !self.hasActivePiPRoute, (phoneSpeed ?? 0) < 1.5 {
                        self.appendLog("진단: BLE \(Int(stale))초째 없음·구간 종료·경로 없음 — 자동 기록 중지")
                        KakaoSafetyService.shared.stop()
                        self.stopLogging(suppressAutoStart: false)
                        continue
                    }
                }
            }
        }
    }

    /// 구간 기록 상태가 실제로 바뀔 때만 @Published에 대입한다(0.7.139).
    private func refreshRecordingState() {
        let recording = recorder.isRecording
        if isRecordingTrip != recording {
            isRecordingTrip = recording
            refreshLocationUsage()
        }
    }

    /// 진행 중 구간의 실시간 거리·시간을 화면에 반영한다.
    /// 기록이 끝났으면 0으로 되돌려 다음 구간 전까지 빈 값이 남지 않게 한다.
    /// 0.2초 샘플마다 불려도 표시 단위(거리 0.01km·시간 1초)가 바뀔 때만 @Published에 대입한다(0.7.139).
    private func refreshActiveTrip() {
        guard recorder.isRecording else {
            if activeTripDistanceKm != 0 { activeTripDistanceKm = 0 }
            if activeTripDurationSeconds != 0 { activeTripDurationSeconds = 0 }
            if activeTripAverageWhPerKm != nil { activeTripAverageWhPerKm = nil }
            return
        }
        // 같은 구간 안에서는 거리가 뒤로 튀지 않게 단조 증가로 유지한다(옛 샘플·GPS 흔들림 차단).
        let distance = max(activeTripDistanceKm, recorder.currentTripDistanceKm)
        if distance - activeTripDistanceKm >= 0.01 {
            activeTripDistanceKm = distance
        }
        let duration = recorder.currentTripDurationSeconds
        if Int(duration) != Int(activeTripDurationSeconds) {
            activeTripDurationSeconds = duration
        }
        let average = recorder.currentTripAverageWhPerKm
        if activeTripAverageWhPerKm != average {
            activeTripAverageWhPerKm = average
        }
    }

    func searchPlaces(keyword: String) async -> [DestinationPlace] {
        let near = locationManager.lastLocation.map {
            (lat: $0.coordinate.latitude, lon: $0.coordinate.longitude)
        }
        let key = kakaoKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            destinationStatus = "설정에서 카카오 REST 키를 먼저 넣어 주세요"
            return []
        }
        do {
            let places = try await KakaoPlaceSearch.search(keyword: keyword, apiKey: key, near: near)
            destinationStatus = "검색 결과 \(places.count)개"
            return places
        } catch {
            destinationStatus = error.localizedDescription
            return []
        }
    }

    /// 주소 한 줄을 카카오 주소 검색으로 좌표로 바꾼다. 집/회사 설정에서 쓴다.
    func geocodeAddress(_ address: String) async -> DestinationPlace? {
        let query = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return nil }
        do {
            return try await KakaoPlaceSearch.geocode(address: query, apiKey: kakaoKey)
        } catch {
            destinationStatus = error.localizedDescription
            return nil
        }
    }

    var homePlace: DestinationPlace? {
        place(name: homeName, address: homeAddress,
              latitudeText: homeLatitudeText, longitudeText: homeLongitudeText)
    }

    var companyPlace: DestinationPlace? {
        place(name: companyName, address: companyAddress,
              latitudeText: companyLatitudeText, longitudeText: companyLongitudeText)
    }

    private func place(name: String, address: String,
                       latitudeText: String, longitudeText: String) -> DestinationPlace? {
        guard let lat = Double(latitudeText), let lon = Double(longitudeText) else { return nil }
        return DestinationPlace(name: name.isEmpty ? address : name,
                                roadAddress: address, lotAddress: "",
                                latitude: lat, longitude: lon)
    }

    func startLocationForDestination() {
        locationManager.requestPermission()
        refreshLocationUsage()
    }

    /// 앱의 포그라운드/백그라운드 전환을 반영한다(0.7.144, 0.7.147 보완).
    /// 백그라운드에서도 주행·기록·경로 안내 중에는 위치 업데이트를 유지하고,
    /// 주차 중이고 기록도 경로 안내도 없을 때만 멈춰 배터리를 아낸다.
    func handleScenePhase(isForeground: Bool) {
        guard appInForeground != isForeground else { return }
        appInForeground = isForeground
        refreshLocationUsage()
    }

    /// 지금 필요한 위치 정밀도를 계산해 LocationManager에 반영한다(0.7.144 → 0.7.147).
    /// - 정밀(최고 정확도): 구간 기록 중 · 기어 D/R 주행 중 · 경로 안내/경유 경로 있음.
    /// - 보통(10m): 앱이 앞에 있거나 기록 중인데 주차 중일 때. 거리 표시·검색·기록 유지용.
    /// - 꺼짐: 백그라운드에서 주차 중이고 기록도 경로 안내도 없을 때만(위치 업데이트 자체를 멈춘다).
    ///
    /// 0.7.147 회귀 수정: 예전에는 `high`만 보고 백그라운드 유지 여부를 정해,
    /// BLE 샘플이 잠깐 낡아 isDrivingContinuity·기어(D/R)가 풀리면 기록 중이어도
    /// 위치 업데이트가 멈췄다. 그러면 iOS가 앱을 정지·종료해 복귀 시 앱이 콜드 스타트되고
    /// 수신 정보·경로 안내 세션이 끊겼다. 이제는 기록 중(isLogging·isRecordingTrip)이거나
    /// 주행(D/R)·활성 경로 안내 중이면 백그라운드에서도 위치 업데이트를 끊지 않는다.
    func refreshLocationUsage() {
        let gearDriving = isDrivingContinuity && (lastSample?.gear.isDriving ?? false)
        let parkedSample = lastSample?.gear == .park
        // 활성 경로 안내: 경유 경로 진행·전송 재시도·앱 길안내(REST/SDK) 살아 있음·카카오 목적지 안내 중.
        let routeGuidance = hasActivePiPRoute || hasActiveRoute || !routeStops.isEmpty
            || KakaoSafetyService.shared.hasActiveTripDestination
        // 앱이 백그라운드로 내려가도 위치 업데이트를 유지해야 하는 상태.
        let keepInBackground = isLogging || isRecordingTrip || gearDriving || routeGuidance
        // 최고 정확도가 필요한 상태: 기록 중 구간 · 기어 D/R 주행 · 활성 경로 안내,
        // 또는 기록 중이면서 주차(P)는 아닌 상태.
        let high = isRecordingTrip || gearDriving || hasActivePiPRoute
            || (isLogging && !parkedSample)
        let active = high || keepInBackground || appInForeground
        // 저정밀 대기 상태에서의 자동 일시정지는 앱이 앞에 있을 때만 허용한다.
        // 백그라운드 유지 중에는 iOS가 앱을 잠들게 두지 않도록 끈다(0.7.147).
        locationManager.configure(active: active, highAccuracy: high, allowAutoPause: appInForeground)
    }

    func distanceText(to place: DestinationPlace) -> String? {
        guard let location = locationManager.lastLocation else { return nil }
        let meters = location.distance(
            from: CLLocation(latitude: place.latitude, longitude: place.longitude))
        if meters < 1000 { return String(format: "%.0fm", meters) }
        return String(format: "%.1fkm", meters / 1000)
    }

    /// 경유지 + 최종 목적지 전송.
    /// - 자동 전환 켜짐: 첫 정차지를 지금 보내고 나머지는 autoSwitchKm km 전에 자동 전송한다.
    /// - 자동 전환 꺼짐(일괄 모드): 경유지+최종 목적지를 한 번에 보내고, 도착 시 앱 안내만 넘긴다.
    func sendRoute(waypoints: [StopDraft], final: StopDraft,
                   purpose: TripPurpose, autoSwitch: Bool,
                   autoSwitchKm: Double = DriveSettings.waypointAutoSwitchKm) {
        routeGeneration += 1
        routeStops = waypoints + [final]
        routeIndex = 0
        // 정차지 중 하나라도 업무용을 켰으면 경로 전체가 업무용이다.
        // 끈 경유지는 업체명 없이 거리만 포함된다(단순 경유).
        routePurpose = routeStops.contains(where: \.businessOn) ? .business : purpose
        routeAutoSwitch = autoSwitch
        // 출퇴근 즐겨찾기는 1~5km(0.7.154), 목적지 화면 슬라이더는 2~10km라서 하한을 1km로 둔다.
        routeAutoSwitchMeters = min(max(autoSwitchKm, 1), 10) * 1000
        routeGroupId = UUID()
        routeCurrentSent = false
        lastRouteSendAttemptAt = nil
        saveRouteState()
        startLocationForDestination()
        startLiveTicker()
        syncPiPRouteActive()
        appendLog("진단: 경유 경로 시작 · 정차지 \(routeStops.count)개 · 자동전환=\(autoSwitch) (\(Self.kmText(routeAutoSwitchMeters)) 전)\(isBatchRoute ? " · 일괄 전송" : "")")
        if isBatchRoute {
            sendBatchStops()
        } else {
            sendCurrentStop()
        }
    }

    func sendNextStop() {
        // 전송 중에 자동 전환과 버튼이 겹쳐 두 번 보내면 routeIndex가 건너뛰어
        // 엉뚱한 목적지가 나가므로, 보내는 중이면 무시한다.
        guard hasActiveRoute, !isSendingDestination else { return }
        routeIndex += 1
        if isBatchRoute {
            // 일괄 전송 모드: 차에는 이미 경유지+최종 목적지가 모두 들어가 있다.
            // BLE 재전송 없이 앱 안내와 상태만 다음 정차지로 바로 넘긴다.
            routeCurrentSent = true
            saveRouteState()
            recordSend(stop: routeStops[routeIndex], index: routeIndex, total: routeStops.count)
            updateActiveRouteText()
            syncPiPRouteActive()
            destinationStatus = "\(routeStops[routeIndex].place.name) 안내로 전환했어요 (차량 경로는 그대로)"
            service.onLog?("일괄 전송 모드: 버튼으로 앱 안내만 \(routeIndex + 1)/\(routeStops.count) \(routeStops[routeIndex].place.name)(으)로 전환")
            return
        }
        routeCurrentSent = false
        saveRouteState()
        syncPiPRouteActive()
        sendCurrentStop()
    }

    /// 도착 확정·안내 종료 때 저장된 경유 경로까지 지운다.
    /// 메모리 상태만 접으면 앱 재실행 때 restoreRouteState가 옛 경유지를 되살린다.
    func clearPersistedRouteState(reason: String) {
        let hadRoute = !routeStops.isEmpty
            || UserDefaults.standard.data(forKey: Self.routeStateKey) != nil
        routeGeneration += 1
        routeStops = []
        routeIndex = 0
        routeCurrentSent = false
        lastRouteSendAttemptAt = nil
        activeRouteText = ""
        saveRouteState()
        syncPiPRouteActive()
        if hadRoute {
            appendLog("진단: 저장된 경유 경로 삭제 · \(reason)")
        }
    }

    func cancelRoute() {
        routeGeneration += 1
        isSendingDestination = false
        routeStops = []
        routeIndex = 0
        routeCurrentSent = false
        saveRouteState()
        activeRouteText = ""
        syncPiPRouteActive()
        destinationStatus = "경로를 취소했어요"
    }

    private func sendCurrentStop() {
        guard routeIndex < routeStops.count else { return }
        let stop = routeStops[routeIndex]
        let index = routeIndex
        let total = routeStops.count
        guard vin.count == 17 else {
            lastRouteSendAttemptAt = Date()
            destinationStatus = "VIN은 17자리여야 합니다"; return
        }
        guard isSendable(stop.place) else {
            // 이름·주소·좌표가 빈 목적지를 보내면 차가 주소 검색을 다시 해
            // A·B·C·D 후보 목록을 띄우므로 여기서 막는다.
            lastRouteSendAttemptAt = Date()
            destinationStatus = "\(stop.place.name) 주소·좌표가 비어 있어 전송하지 않았어요"
            service.onLog?("목적지 전송 건너뜀: 주소·좌표 비어 있음 · \(stop.place.name) · \(stop.place.address)")
            return
        }
        service.saveVIN(vin)
        lastRouteSendAttemptAt = Date()
        let generation = routeGeneration
        isSendingDestination = true
        destinationStatus = "\(stop.place.name) 전송 중..."
        updateActiveRouteText()
        Task {
            do {
                try await service.sendDestination(vin: vin, place: stop.place)
                // 그 사이 새 목적지를 보냈으면 옛 전송 완료가 새 상태를 덮지 않는다.
                guard generation == routeGeneration else { return }
                routeCurrentSent = true
                saveRouteState()
                recordSend(stop: stop, index: index, total: total)
                #if canImport(ActivityKit)
                LiveActivityManager.shared.start(destination: stop.place.name,
                                                 sample: lastSample, reason: "목적지 전송")
                #endif
                self.syncPiPRouteActive()
                PiPManager.shared.prepareIfEnabled()
                if index < total - 1 {
                    destinationStatus = routeAutoSwitch
                        ? "\(stop.place.name) 전송 완료. \(Self.kmText(routeAutoSwitchMeters)) 전에 다음 목적지를 자동 전송해요"
                        : "\(stop.place.name) 전송 완료."
                } else {
                    destinationStatus = "\(stop.place.name) 전송 완료"
                    routeStops = []
                    routeIndex = 0
                    routeCurrentSent = false
                    saveRouteState()
                    activeRouteText = ""
                }
            } catch {
                guard generation == routeGeneration else { return }
                // 실패해도 경로를 버리지 않는다. 타이머가 20초 간격으로 현재 정차지를
                // 다시 보내므로, 자동 전환 전송이 한 번 실패해도 다음 목적지가 나간다.
                routeCurrentSent = false
                saveRouteState()
                destinationStatus = "전송 실패(자동 재시도 예정): \(error.localizedDescription)"
                service.onLog?("목적지 BLE 전송 실패: \(error.localizedDescription) · 20초 후 재시도")
            }
            isSendingDestination = false
            updateActiveRouteText()
            self.syncPiPRouteActive()
        }
    }

    /// 경유지 자동 전환이 꺼져 있을 때 routeStops 전체(경유지 + 최종 목적지)를
    /// field 90 `waypoints` 한 문자열로 묶어 차에 한 번에 보낸다(0.7.111).
    /// 첫 정차지의 전송 기록만 남기고, 앱 안내는 기존처럼 그룹의 stopIndex로
    /// 현재 정차지를 따라간다. 도착하면 checkAutoSwitch가 앱 안내만 다음 정차지로 넘긴다.
    private func sendBatchStops() {
        guard !routeStops.isEmpty else { return }
        let stops = routeStops
        let total = stops.count
        guard vin.count == 17 else {
            lastRouteSendAttemptAt = Date()
            destinationStatus = "VIN은 17자리여야 합니다"; return
        }
        if let invalid = stops.first(where: { !isSendable($0.place) }) {
            lastRouteSendAttemptAt = Date()
            destinationStatus = "\(invalid.place.name) 주소·좌표가 비어 있어 전송하지 않았어요"
            service.onLog?("목적지 일괄 전송 건너뜀: 주소·좌표 비어 있음 · \(invalid.place.name) · \(invalid.place.address)")
            return
        }
        service.saveVIN(vin)
        lastRouteSendAttemptAt = Date()
        let generation = routeGeneration
        isSendingDestination = true
        destinationStatus = "경유지 \(total - 1)곳+최종 목적지 일괄 전송 중..."
        updateActiveRouteText()
        Task {
            do {
                try await service.sendDestinations(vin: vin, places: stops.map(\.place))
                guard generation == routeGeneration else { return }
                routeCurrentSent = true
                saveRouteState()
                recordSend(stop: stops[0], index: 0, total: total)
                #if canImport(ActivityKit)
                LiveActivityManager.shared.start(destination: stops[0].place.name,
                                                 sample: lastSample, reason: "목적지 일괄 전송")
                #endif
                self.syncPiPRouteActive()
                PiPManager.shared.prepareIfEnabled()
                destinationStatus = "경유지 \(total - 1)곳과 최종 목적지를 한 번에 전송했어요. \(stops[0].place.name) 도착하면 다음 목적지 안내로 자동 전환돼요"
            } catch {
                guard generation == routeGeneration else { return }
                routeCurrentSent = false
                saveRouteState()
                destinationStatus = "전송 실패(자동 재시도 예정): \(error.localizedDescription)"
                service.onLog?("목적지 BLE 일괄 전송 실패: \(error.localizedDescription) · 20초 후 재시도")
            }
            isSendingDestination = false
            updateActiveRouteText()
            self.syncPiPRouteActive()
        }
    }

    private func updateActiveRouteText() {
        guard hasActiveRoute else {
            if !activeRouteText.isEmpty { activeRouteText = "" }
            return
        }
        let current = routeStops[routeIndex]
        let next = routeStops[routeIndex + 1]
        var text = "현재: \(current.place.name) → 다음: \(next.place.name)"
        if let location = locationManager.lastLocation {
            let meters = location.distance(from: CLLocation(
                latitude: current.place.latitude, longitude: current.place.longitude))
            text += String(format: " · 경유지까지 %.1fkm", meters / 1000)
        }
        text += routeAutoSwitch ? " · \(Self.kmText(routeAutoSwitchMeters)) 전 자동 전환" : " · 일괄 전송(도착 시 자동 전환)"
        if activeRouteText != text { activeRouteText = text }
    }

    /// 현재 경유지 설정 거리(routeAutoSwitchMeters) 이내면 다음 목적지를 자동 전송한다.
    /// 폰 GPS 콜백·BLE 샘플·1초 타이머 세 경로에서 모두 호출돼,
    /// 어느 한쪽이 멈춰도(BLE 공백, 백그라운드 위치 정지) 판정이 이어진다.
    /// 일괄 전송 모드(자동 전환 꺼짐)에서는 BLE 재전송 없이 앱 안내만 다음 정차지로 넘긴다.
    private func checkAutoSwitch(location: CLLocation, source: String) {
        guard hasActiveRoute else { return }
        let current = routeStops[routeIndex]
        let meters = location.distance(from: CLLocation(
            latitude: current.place.latitude, longitude: current.place.longitude))
        updateActiveRouteText()
        // 3km 안쪽부터는 판정 상태를 30초 간격으로 남겨, 안 됐을 때 원인을 볼 수 있게 한다.
        if meters <= 3000,
           lastAutoSwitchDiagLogAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
            lastAutoSwitchDiagLogAt = Date()
            appendLog("진단: 경유 자동전환 판정 · 경유지까지 \(Int(meters))m · 출처=\(source) · 자동=\(routeAutoSwitch) · 전송중=\(isSendingDestination) · 현재전송됨=\(routeCurrentSent) · 정확도=\(Int(location.horizontalAccuracy))m")
        }
        guard routeCurrentSent, !isSendingDestination else { return }
        // 정확도가 너무 낮으면 엉뚱한 위치로 조기 전환할 수 있어 건너뛴다.
        if location.horizontalAccuracy > 200 { return }
        if !routeAutoSwitch {
            // 일괄 전송 모드: 현재 정차지 150m 이내 진입 시 차량에 다시 보내지 않고
            // 앱 routeIndex만 다음 정차지로 넘겨 TBT·단속 안내·상태 표시를 차량 내비와 맞춘다.
            if meters <= Self.batchWaypointArrivalMeters {
                advanceBatchStop(meters: meters, source: source)
            }
            return
        }
        if meters <= routeAutoSwitchMeters {
            service.onLog?("경유지 \(Self.kmText(routeAutoSwitchMeters)) 이내 (\(Int(meters))m · \(source)), 다음 목적지 자동 전송")
            sendNextStop()
        }
    }

    /// 일괄 전송 모드에서 경유지 도착 시 차량 BLE 재전송 없이 앱 안내만 다음 정차지로 넘긴다.
    private func advanceBatchStop(meters: Double, source: String) {
        guard hasActiveRoute, !routeAutoSwitch else { return }
        let completed = routeStops[routeIndex]
        routeIndex += 1
        routeCurrentSent = true
        saveRouteState()
        let stop = routeStops[routeIndex]
        let index = routeIndex
        let total = routeStops.count
        service.onLog?("경유지 도착(\(Int(meters))m · \(source)) — 차량 재전송 없이 앱 안내를 \(index + 1)/\(total) \(stop.place.name)(으)로 전환 (\(completed.place.name) 경유)")
        recordSend(stop: stop, index: index, total: total)
        updateActiveRouteText()
        syncPiPRouteActive()
    }

    /// 자동 전환 거리를 화면·로그 문구에 쓰이는 짧은 문자열로 만든다(2km·3.5km).
    static func kmText(_ meters: Double) -> String {
        let km = meters / 1000
        if abs(km - km.rounded()) < 0.01 { return "\(Int(km.rounded()))km" }
        return String(format: "%.1fkm", km)
    }

    /// 현재 정차지 전송이 실패한 상태면 20초 간격으로 다시 보낸다.
    private func retryUnsentRouteStopIfNeeded() {
        guard !routeStops.isEmpty, !routeCurrentSent, !isSendingDestination else { return }
        if let last = lastRouteSendAttemptAt, Date().timeIntervalSince(last) < 20 { return }
        appendLog("진단: 미전송 정차지 재시도 · \(routeIndex + 1)/\(routeStops.count) \(routeStops[routeIndex].place.name)\(isBatchRoute ? " (일괄)" : "")")
        if isBatchRoute {
            sendBatchStops()
        } else {
            sendCurrentStop()
        }
    }

    private func recordSend(stop: StopDraft, index: Int, total: Int) {
        let record = SendRecord(
            groupId: routeGroupId,
            sentAt: Date(),
            stopIndex: index,
            stopCount: total,
            isWaypoint: index < total - 1,
            autoSwitch: routeAutoSwitch,
            purpose: routePurpose,
            kind: stop.kind,
            placeName: stop.place.name,
            roadAddress: stop.place.roadAddress,
            lotAddress: stop.place.lotAddress,
            latitude: stop.place.latitude,
            longitude: stop.place.longitude,
            isClient: stop.effectiveIsClient,
            clientName: stop.effectiveClientName
        )
        sendRecords.append(record)
        trimSendRecords()
        sessionSentGroupIds.insert(routeGroupId)
        Self.saveSendRecords(sendRecords)
    }

    var sendRecordsDescending: [SendRecord] {
        if let cached = cachedSendRecordsDescending { return cached }
        let sorted = sendRecords.sorted { $0.sentAt > $1.sentAt }
        cachedSendRecordsDescending = sorted
        return sorted
    }

    /// 가장 최근 전송 기록. 전체 정렬 없이 max 탐색으로 구해 캐시한다(샘플마다 호출됨).
    var latestSendRecord: SendRecord? {
        if let cached = cachedLatestSendRecord { return cached }
        let latest = sendRecords.max { $0.sentAt < $1.sentAt }
        cachedLatestSendRecord = latest
        return latest
    }

    /// 전송 기록은 최근 100개까지만 유지한다(오래된 기록부터 버린다).
    private func trimSendRecords() {
        guard sendRecords.count > 100 else { return }
        sendRecords = Array(sendRecords.sorted { $0.sentAt < $1.sentAt }.suffix(100))
    }

    /// 주행 중 경유지를 끼워 넣을 때 쓸 현재 최종 목적지.
    /// 목적지 하나로 가는 중이면 마지막 전송 기록(최종 목적지)을 그대로
    /// 최종 목적지로 채워, 경유지만 검색해 추가하면 바로 전송할 수 있게 한다.
    /// 이미 경유 경로가 진행 중이거나 도착·안내 종료된 목적지는 채우지 않는다.
    func currentFinalStopForWaypoint() -> (stop: StopDraft, purpose: TripPurpose)? {
        guard !hasActiveRoute,
              let record = sendRecordsDescending.first(where: { !$0.isWaypoint }),
              Date().timeIntervalSince(record.sentAt) < 12 * 3600 else { return nil }
        let defaults = UserDefaults.standard
        let arrivedGroup = defaults.string(forKey: "guidanceArrivedGroupId") ?? ""
        let endedGroup = defaults.string(forKey: "guidanceEndedGroupId") ?? ""
        guard arrivedGroup != record.groupId.uuidString,
              endedGroup != record.groupId.uuidString else { return nil }
        // 업무용 토글 복원: 거래처였던 장소와 업무 복귀(집/회사)만 켜진 상태로 채운다.
        // 단순 경유였던 장소는 꺼진 상태라 업체명이 다시 들어가지 않는다.
        let wasBusiness = record.purpose == .business
            && (record.kind != .place || record.isClient)
        let stop = StopDraft(place: record.place, kind: record.kind,
                             isClient: record.isClient && record.purpose == .business,
                             clientName: record.clientName.isEmpty
                                 ? record.placeName : record.clientName,
                             isBusiness: wasBusiness)
        return (stop, record.purpose)
    }

    // MARK: - 내비 모드(KNNaviView)에서 고른 목적지·경유지 반영 (0.7.118)

    /// 지금 앱이 안내 중인 목적지 그룹의 정차지 기록(경유지 → 최종 목적지 순).
    /// 12시간이 지난 기록이나 도착·안내 종료된 그룹은 쓰지 않는다.
    private func currentNaviRouteRecords() -> [SendRecord] {
        guard let latest = sendRecordsDescending.first,
              Date().timeIntervalSince(latest.sentAt) < 12 * 3600 else { return [] }
        let defaults = UserDefaults.standard
        let arrived = defaults.string(forKey: "guidanceArrivedGroupId") ?? ""
        let ended = defaults.string(forKey: "guidanceEndedGroupId") ?? ""
        if arrived == latest.groupId.uuidString || ended == latest.groupId.uuidString { return [] }
        return sendRecords.filter { $0.groupId == latest.groupId }
            .sorted { $0.stopIndex < $1.stopIndex }
    }

    /// 내비 모드에서 새 목적지·경유지를 고르면 지금 진행 중이던 BLE 경유 경로 자동 전송 상태를 정리한다.
    /// 새 경로는 내비 모드(KNSDK)가 기준이므로 예전 경로의 자동 전환이 뒤늦게 차로 나가지 않게 한다.
    private func clearBleRouteForNaviPick() {
        guard !routeStops.isEmpty || isSendingDestination || !activeRouteText.isEmpty else { return }
        routeGeneration += 1
        isSendingDestination = false
        routeStops = []
        routeIndex = 0
        routeCurrentSent = false
        lastRouteSendAttemptAt = nil
        activeRouteText = ""
        saveRouteState()
    }

    /// 내비 모드(KNNaviView) 안에서 고른 장소를 앱 목적지 상태와 주행기록에 반영한다(0.7.118).
    /// - role == .waypoint: 지금 최종 목적지를 그대로 두고 경유지로 앞에 추가한다.
    /// - role == .destination: 최종 목적지를 이 장소로 바꿑다(기존 경유지는 산다).
    /// - 업무용/개인용 purpose는 전송 기록(SendRecord)에 남아 LogbookStore.autoLink가
    ///   목적지별로 주행구간에 그대로 적용한다(앱 목적지 전송과 같은 규칙).
    /// - 차량으로의 BLE 전송은 하지 않는다. 내비 모드 안에서 이미 경로(KNTrip)가 잡혔기 때문이다.
    /// - 반환: 내비 경로(KNTrip)를 맞출 때 쓸 최종 목적지와 경유지 목록.
    @discardableResult
    func applyNaviPickedPlace(_ place: DestinationPlace, role: NaviPlaceRole,
                              purpose: TripPurpose, kind: StopKind = .place)
    -> (goal: DestinationPlace, vias: [DestinationPlace], groupId: UUID) {
        let picked = StopDraft(place: place, kind: kind,
                               isClient: purpose == .business && kind == .place,
                               clientName: kind == .place ? place.name : "",
                               isBusiness: purpose == .business)
        let previous = currentNaviRouteRecords()
        var stops: [StopDraft] = []
        var stopPurposes: [TripPurpose] = []
        if role == .waypoint, let final = previous.last {
            // 기존 경유지 → 새 경유지 → (같은) 최종 목적지 순으로 둔다.
            for record in previous.dropLast() {
                stops.append(StopDraft(place: record.place, kind: record.kind,
                                       isClient: record.isClient && record.purpose == .business,
                                       clientName: record.clientName,
                                       isBusiness: record.purpose == .business
                                           && (record.kind != .place || record.isClient)))
            }
            stops.append(picked)
            stops.append(StopDraft(place: final.place, kind: final.kind,
                                   isClient: final.isClient && final.purpose == .business,
                                   clientName: final.clientName,
                                   isBusiness: final.purpose == .business
                                       && (final.kind != .place || final.isClient)))
            // 하나라도 업무용을 켰거나 원래 업무 경로였으면 전체가 업무용이다.
            // 끈 경유지는 업체명 없이 거리만 포함된다.
            let anyBusiness = stops.contains(where: \.businessOn)
                || previous.contains { $0.purpose == .business }
            stopPurposes = Array(repeating: anyBusiness ? .business : .personal,
                                 count: stops.count)
        } else {
            stops = [picked]
            stopPurposes = [purpose]
        }
        let groupId = UUID()
        let total = stops.count
        let now = Date()
        for (index, stop) in stops.enumerated() {
            let record = SendRecord(
                groupId: groupId,
                sentAt: now.addingTimeInterval(Double(index) * 0.001),
                stopIndex: index,
                stopCount: total,
                isWaypoint: index < total - 1,
                autoSwitch: false,
                purpose: stopPurposes[index],
                kind: stop.kind,
                placeName: stop.place.name,
                roadAddress: stop.place.roadAddress,
                lotAddress: stop.place.lotAddress,
                latitude: stop.place.latitude,
                longitude: stop.place.longitude,
                isClient: stop.effectiveIsClient,
                clientName: stop.effectiveClientName,
                naviPicked: true
            )
            sendRecords.append(record)
        }
        trimSendRecords()
        Self.saveSendRecords(sendRecords)
        sessionSentGroupIds.insert(groupId)
        clearBleRouteForNaviPick()
        let goal = stops[total - 1].place
        let vias = stops.dropLast().map(\.place)
        destinationStatus = role == .waypoint
            ? "내비 모드 경유지 추가: \(place.name) (\(purpose.label))"
            : "내비 모드 목적지 설정: \(place.name) (\(purpose.label))"
        appendLog("진단: 내비 모드 \(role == .waypoint ? "경유지 추가" : "목적지 설정") · \(place.name) · \(purpose.label)\(kind == .place ? "" : " · \(kind.rawValue)") · 경유지 \(vias.count)곳 · 최종 \(goal.name)")
        // 이미 기록된 구간에도 방금 고른 업무용/개인용을 바로 반영한다.
        syncLogbookFromRecorder()
        syncPiPRouteActive()
        return (goal, vias, groupId)
    }

    /// 최근 전송 목록용. 집/회사는 처음부터 넣지 않는다.
    /// (차계부 자동 연결용 내부 전송 기록은 그대로 유지한다.)
    var recentSendRecords: [SendRecord] {
        if let cached = cachedRecentSendRecords { return cached }
        let recent = sendRecordsDescending.filter { $0.kind == .place }
        cachedRecentSendRecords = recent
        return recent
    }

    func deleteSendRecord(id: UUID) {
        sendRecords.removeAll { $0.id == id }
        Self.saveSendRecords(sendRecords)
    }

    private static let sendRecordsKey = "sendRecords"

    private static func loadSendRecords() -> [SendRecord] {
        guard let data = UserDefaults.standard.data(forKey: sendRecordsKey),
              let records = try? JSONDecoder().decode([SendRecord].self, from: data)
        else { return [] }
        // 예전에 쌓인 기록이 많아도 최근 100개만 불러온다.
        guard records.count > 100 else { return records }
        return Array(records.sorted { $0.sentAt < $1.sentAt }.suffix(100))
    }

    private static func saveSendRecords(_ records: [SendRecord]) {
        if let data = try? JSONEncoder().encode(records) {
            UserDefaults.standard.set(data, forKey: sendRecordsKey)
        }
    }

    func clearLog() {
        logStore.clear()
        logText = ""
        if hasLogs { hasLogs = false }
    }

    /// 설정 화면 등에서 실제로 진단 로그를 볼 때 최신 내용으로 채운다(0.7.139).
    func refreshLogText() {
        logText = logStore.text
        let hasAny = !logText.isEmpty
        if hasLogs != hasAny { hasLogs = hasAny }
    }

    func makeLogFile() -> URL? {
        refreshLogText()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("tesla-logger-log.txt")
        do { try logText.write(to: url, atomically: true, encoding: .utf8); return url }
        catch { return nil }
    }

    func resetKey() {
        guard !isLogging else { statusText = "기록을 먼저 중지하세요"; return }
        service.resetKey()
        statusText = "키를 지웠습니다. 차량에서도 키를 삭제하고 다시 페어링하세요"
    }

    func deleteLegs(at offsets: IndexSet) {
        recorder.deleteLegs(at: offsets, sortedDescending: legsDescending)
        legs = recorder.legs
        backupAfterEdit(dateKey: nil)
    }

    var legsDescending: [TripLeg] {
        if let cached = cachedLegsDescending { return cached }
        let sorted = legs.sorted { $0.startAt > $1.startAt }
        cachedLegsDescending = sorted
        return sorted
    }

    // MARK: - 구글 드라이브 자동 백업

    /// 주행 구간이 새로 확정되면 로그북에 반영하고,
    /// 구글 드라이브 연결 + 자동 백업 설정이 켜져 있으면 해당 월의 두 CSV를 백그라운드로 병합 업로드한다.
    private func handleFinalizedLeg(_ leg: TripLeg) {
        logbook.sync(appLegs: [leg], sends: sendRecords,
                     home: homePlace, company: companyPlace)
        appendLog("주행 구간 확정: \(String(format: "%.2f", leg.distanceKm))km")
        let ym = Self.yearMonth(for: leg.startAt)
        enqueueBackup(year: ym.year, month: ym.month, reason: "주행 확정")
    }

    /// 기록기(recorder)에 쌓인 앱 주행 구간 중 아직 로그북에 없는 구간을 모두 반영한다.
    func syncLogbookFromRecorder() {
        logbook.sync(appLegs: legs, sends: sendRecords,
                     home: homePlace, company: companyPlace)
    }

    /// 앱 시작·포그라운드 복귀 시 백업. 데이터 있는 모든 월을 대상으로 한다.
    func backupOnLaunch() {
        if let last = lastLaunchBackupAt, Date().timeIntervalSince(last) < 600 { return }
        lastLaunchBackupAt = Date()
        syncLogbookFromRecorder()
        // 백업 전에 외근 기록 병합을 한 번 더 보장한다(수동 초안 + 집 복귀 구간 등).
        logbook.autoRegisterAll()
        for ym in backupMonths() {
            enqueueBackup(year: ym.year, month: ym.month, reason: "앱 시작")
        }
    }

    /// 분류·수정·확정·삭제 직후 해당 월 백업.
    private func backupAfterEdit(dateKey: String?) {
        if let dateKey, dateKey.count >= 7,
           let year = Int(dateKey.prefix(4)),
           let month = Int(dateKey.dropFirst(5).prefix(2)) {
            enqueueBackup(year: year, month: month, reason: "분류·수정")
        } else {
            let ym = Self.yearMonth(for: Date())
            enqueueBackup(year: ym.year, month: ym.month, reason: "분류·수정")
        }
    }

    /// 구글 드라이브 연결 직후 드라이브로그/주행기록·차계부 폴더를 만들고
    /// 현재 월과 데이터가 있는 월의 CSV 두 개를 바로 만들어 올린다.
    func connectGoogleDrive() async {
        await driveSync.connect()
        guard driveSync.isConnected else { return }
        appendLog("구글 드라이브 연결 성공 - 백업 폴더/CSV 준비")
        syncLogbookFromRecorder()
        do {
            _ = try await driveSync.ensureBackupFolders()
        } catch {
            driveSync.statusText = "백업 폴더 준비 실패: \(error.localizedDescription)"
            appendLog("드라이브 폴더 준비 실패: \(error.localizedDescription)")
            return
        }
        for ym in backupMonths() {
            await uploadBackupMonth(year: ym.year, month: ym.month, reason: "연결 직후")
        }
    }

    /// 자동 백업 Task를 순서대로 실행해 같은 파일을 동시에 쓰지 않게 한다.
    private func enqueueBackup(year: Int, month: Int, reason: String) {
        guard DriveSettings.googleDriveAutoBackup else {
            driveSync.statusText = "백업 꺼짐: 설정에서 구글 드라이브 백업을 켜 주세요"
            appendLog("드라이브 백업 건너뜀(\(reason)): 자동 백업 설정 꺼짐")
            return
        }
        guard driveSync.isConnected else {
            driveSync.statusText = "백업 대기: 구글 드라이브 연결이 필요해요 (주행기록 탭에서 연결)"
            appendLog("드라이브 백업 건너뜀(\(reason)): 구글 드라이브 미연결")
            return
        }
        let previous = backupQueue
        backupQueue = Task { @MainActor [weak self] in
            _ = await previous?.value
            guard let self else { return }
            await self.uploadBackupMonth(year: year, month: month, reason: reason)
        }
    }

    /// 해당 연/월의 주행기록 CSV(기존 행 보존 + 새 행 병합)와
    /// 차계부 엑셀(기존 파일/셀 값 보존 + 빈 날짜만 채움)을 드라이브에 저장한다.
    /// 실패해도 주행 기록/앱 동작은 막지 않고 statusText와 로그에만 남긴다.
    func uploadBackupMonth(year: Int, month: Int, reason: String) async {
        let csvName = logbook.monthlyCSVFileName(year: year, month: month)
        let xlsxName = logbook.monthlyLogbookFileName(year: year, month: month)
        do {
            let tripsResult = try await driveSync.mergeMonthlyCSV(
                fileName: csvName,
                data: Self.csvData(logbook.monthlyCSV(year: year, month: month)),
                folderName: GoogleDriveSync.tripsFolderName,
                keyColumns: ["시작 일시"]
            )
            let xlsxResult = try await uploadLogbookWorkbook(year: year, month: month, fileName: xlsxName)
            let time = DateFormatter()
            time.dateFormat = "HH:mm"
            driveSync.statusText = "백업 완료 \(time.string(from: Date())) · \(csvName) \(tripsResult.summary), \(xlsxName) \(xlsxResult)"
            appendLog("드라이브 백업(\(reason)) \(csvName)/\(xlsxName): "
                + "주행기록 \(tripsResult.summary), 차계부 \(xlsxResult)")
        } catch {
            driveSync.statusText = "드라이브 백업 실패: \(error.localizedDescription)"
            appendLog("드라이브 백업 실패(\(reason)) \(csvName)/\(xlsxName): \(error.localizedDescription)")
        }
    }

    /// 차계부 엑셀을 만든다. 드라이브에 같은 달 파일이 있으면 그 파일을 양식으로 써서
    /// 기존 시트/셀 값을 보존한 채 비어 있는 날짜 행만 채우고, 없으면 앱 번들 양식으로 새로 만든다.
    private func uploadLogbookWorkbook(year: Int, month: Int, fileName: String) async throws -> String {
        let existing = try await driveSync.downloadBackupFile(
            fileName: fileName, folderName: GoogleDriveSync.logbookFolderName)
        let templateData: Data
        if let existing {
            templateData = existing
        } else {
            guard let templateURL = Bundle.main.url(forResource: "logbook-template", withExtension: "xlsx"),
                  let bundled = try? Data(contentsOf: templateURL) else {
                throw GoogleDriveSyncError.invalidInput("엑셀 양식 파일을 찾지 못했습니다.")
            }
            templateData = bundled
        }
        let rows = logbook.dayLogs(year: year, month: month).map { dayLog -> WorkbookDayRow in
            let day = Int(dayLog.dateKey.split(separator: "-").last ?? "") ?? 1
            return WorkbookDayRow(day: day, departure: dayLog.departure,
                                  clients: dayLog.clients, clientKm: dayLog.clientKm,
                                  destName: dayLog.destName, destKm: dayLog.destKm)
        }
        let workbook = try LogbookWorkbook.makeWorkbook(template: templateData,
                                                        year: year, month: month, rows: rows)
        if let existing, existing == workbook {
            driveSync.statusText = "\(GoogleDriveSync.rootFolderName)/\(GoogleDriveSync.logbookFolderName)/\(fileName) 변경 없음"
            return "변경 없음"
        }
        try await driveSync.uploadBackupFile(fileName: fileName, data: workbook,
                                             folderName: GoogleDriveSync.logbookFolderName,
                                             mimeType: GoogleDriveSync.xlsxMimeType)
        return existing == nil ? "새로 저장" : "기존 값 보존 후 업데이트"
    }

    /// 현재 월과 로그북에 데이터가 있는 월 목록(오름차순).
    private func backupMonths() -> [(year: Int, month: Int)] {
        var keys = Set<String>()
        for leg in logbook.legs { keys.insert(String(leg.dateKey.prefix(7))) }
        for dayLog in logbook.dayLogs { keys.insert(String(dayLog.dateKey.prefix(7))) }
        keys.insert(Self.monthKey(for: Date()))
        return keys.compactMap { key -> (year: Int, month: Int)? in
            let parts = key.split(separator: "-")
            guard parts.count == 2,
                  let year = Int(parts[0]), let month = Int(parts[1]) else { return nil }
            return (year, month)
        }.sorted { ($0.year, $0.month) < ($1.year, $1.month) }
    }

    private static func yearMonth(for date: Date) -> (year: Int, month: Int) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Seoul") ?? .current
        let components = calendar.dateComponents([.year, .month], from: date)
        return (components.year ?? 2000, components.month ?? 1)
    }

    private static func monthKey(for date: Date) -> String {
        let ym = yearMonth(for: date)
        return String(format: "%04d-%02d", ym.year, ym.month)
    }

    private static func csvData(_ csv: String) -> Data {
        var data = Data([0xEF, 0xBB, 0xBF])
        data.append(Data(csv.utf8))
        return data
    }

    private func appendLog(_ message: String) {
        logStore.add(message)
        if !hasLogs { hasLogs = true }
    }

}
