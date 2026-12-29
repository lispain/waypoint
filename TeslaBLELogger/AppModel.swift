import Foundation
import Combine
import CoreLocation

@MainActor
final class AppModel: ObservableObject {
    @Published var vin: String = ""
    @Published var vehicleName: String = "모델Y"
    @Published var statusText: String = "대기 중"
    /// 선택된 탭(웨이포인트: 0 목적지 · 1 설정).
    @Published var selectedTab: Int = 0 {
        didSet {
            guard oldValue != selectedTab else { return }
            refreshLocationUsage()
        }
    }
    @Published var isLogging = false
    /// 최신 BLE 샘플. 화면에 표시하는 값이 없어(연결 표시는 isBLESampleFresh·statusText)
    /// @Published로 두지 않는다. 주행 중 0.2초·주차 중 2초 폴링마다 전체 뷰가
    /// 재렌더되는 것을 막기 위함이며, 내부 판정(기어·역행 검사)은 그대로 쓴다.
    var lastSample: VehicleSample?
    /// BLE 샘플이 최근(12초 이내)에 들어왔는지. 설정 탭 '연결됨' 표시에 쓴다.
    /// 샘플 수신 때와 1초 타이머에서 갱신한다.
    @Published private(set) var isBLESampleFresh = false
    private static let sampleFreshSeconds: TimeInterval = 12
    /// 폰 GPS 최신 위치. 경유지 자동 전환 판정과 거리 표시에 쓴다.
    @Published var lastPhoneLocation: CLLocation?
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
        }
    }
    /// 정렬 캐시. 렌더마다 전체 정렬하지 않도록 sendRecords가 바뀔 때만 비운다.
    private var cachedSendRecordsDescending: [SendRecord]?
    private var cachedRecentSendRecords: [SendRecord]?
    // 같은 값 재대입 시 디바운스 저장 예약이 일어나지 않게 oldValue 가드를 둔다(카카오 키와 동일).
    @Published var homeName: String = "집" { didSet { if oldValue != homeName { saveSetting(homeName, "homeName") } } }
    @Published var homeAddress: String = "" { didSet { if oldValue != homeAddress { saveSetting(homeAddress, "homeAddress") } } }
    @Published var homeLatitudeText: String = "" { didSet { if oldValue != homeLatitudeText { saveSetting(homeLatitudeText, "homeLatitude") } } }
    @Published var homeLongitudeText: String = "" { didSet { if oldValue != homeLongitudeText { saveSetting(homeLongitudeText, "homeLongitude") } } }
    @Published var companyName: String = "회사" { didSet { if oldValue != companyName { saveSetting(companyName, "companyName") } } }
    @Published var companyAddress: String = "" { didSet { if oldValue != companyAddress { saveSetting(companyAddress, "companyAddress") } } }
    @Published var companyLatitudeText: String = "" { didSet { if oldValue != companyLatitudeText { saveSetting(companyLatitudeText, "companyLatitude") } } }
    @Published var companyLongitudeText: String = "" { didSet { if oldValue != companyLongitudeText { saveSetting(companyLongitudeText, "companyLongitude") } } }
    @Published var activeRouteText = ""

    /// 사용자가 방금 연결을 중지했을 때, 이 시간 동안은 자동 연결을 건너뛴다.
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
    /// 경유지별 자동 전환 거리(m). 경유지(정차지) 순서와 같고, 없거나 넘치면 routeAutoSwitchMeters를 쓴다.
    private var routeAutoSwitchMetersPerStop: [Double]?
    private var routeGroupId = UUID()
    /// 현재 정차지 전송이 성공했는지. 실패하면 자동 재시도하고,
    /// 성공 전에는 다음 목적지로 넘어가지 않는다.
    private var routeCurrentSent = false
    /// 전송 세대. 새 경로를 보내거나 취소하면 올라가서, 늦게 끝난 옛 전송
    /// (경유지 재시도 등)이 새 목적지 기록·상태를 덮지 못하게 한다.
    private var routeGeneration = 0
    private var lastRouteSendAttemptAt: Date?
    private var lastAutoSwitchDiagLogAt: Date?
    /// 미전송 정차지 자동 재시도 상태(0.1.18). 같은 정차지는 차량이 연결(.connected)돼
    /// 있을 때만, 실패 후 20초 간격으로 최대 2회까지만 자동 재시도한다.
    private var routeRetryKey: String?
    private var routeAutoRetryCount = 0
    private var routeAutoRetrySuspended = false
    private var lastRouteSendFailureAt: Date?
    private var routeRetryBlockedLogKey: String?
    /// 실패한 정차지에 대해 자동으로 다시 보내는 최대 횟수.
    private static let maxDestinationAutoRetries = 2
    /// 전송 실패·시간 초과 뒤 다음 자동 재시도까지 최소 간격(초).
    private static let destinationRetryCooldownSeconds: TimeInterval = 20
    /// 앱 재시작 때 저장된 미전송 정차지가 이 시간(초)보다 오래됐으면 자동 재전송하지 않는다.
    private static let staleUnsentStopAutoRetryMaxAgeSeconds: TimeInterval = 6 * 3600
    var hasActiveRoute: Bool { !routeStops.isEmpty && routeIndex < routeStops.count - 1 }

    /// 지금 향하는 정차지의 재시도 식별자(그룹 ID + 정차지 순번 + 정차지 ID).
    private var currentRouteRetryKey: String {
        guard routeIndex < routeStops.count else { return "" }
        return "\(routeGroupId.uuidString)#\(routeIndex)#\(routeStops[routeIndex].id.uuidString)"
    }

    /// 경유지 자동 전환이 꺼진 '일괄 전송' 모드인가(0.7.111).
    /// 경유지+최종 목적지를 한 번의 BLE(field 90)로 보내고, 도착하면 차량 재전송 없이
    /// 앱 안내(routeIndex)만 다음 정차지로 넘긴다. 경유지가 없으면 단일 전송과 같아 false.
    var isBatchRoute: Bool { routeStops.count > 1 && !routeAutoSwitch }
    /// 진행 중 경로가 일괄 전송 모드인지(화면 버튼·문구용).
    var activeRouteIsBatch: Bool { hasActiveRoute && !routeAutoSwitch }
    /// 일괄 전송 모드에서 현재 정차지에 이 거리(m) 이내로 들어오면 다음 정차지로 앱 안내를 넘긴다.
    private static let batchWaypointArrivalMeters: Double = 150

    /// 진행 중인 경로 작업이 있는지(경유 경로 진행 중 또는 현재 정차지 전송 재시도 중).
    /// 위치 정밀도 유지와 자동 연결 종료 판정에 쓴다.
    var hasRouteWork: Bool {
        hasActiveRoute || isSendingDestination
            || (!routeStops.isEmpty && !routeCurrentSent)
    }

    /// 1초 타이머용 폰 GPS 속도(m/s). 최근 30초 안의 유효한 위치가 없으면 nil.
    private func currentPhoneSpeedMps(now: Date = Date()) -> Double? {
        guard let location = lastPhoneLocation,
              now.timeIntervalSince(location.timestamp) < 30,
              location.speed >= 0 else { return nil }
        return location.speed
    }

    /// BLE 샘플 신선도(최근 12초 이내 수신)를 갱신한다. 1초 타이머와 샘플 수신 때마다 부른다.
    private func refreshSampleFreshness(now: Date = Date()) {
        let fresh = lastSampleAt.map { now.timeIntervalSince($0) < Self.sampleFreshSeconds } ?? false
        // 차량 BLE 샘플이 들어오면 백그라운드 자동 절전 카운트다운을 취소한다(0.2.7).
        if fresh { backgroundIdleStartedAt = nil }
        guard isBLESampleFresh != fresh else { return }
        isBLESampleFresh = fresh
        refreshLocationUsage()
    }

    private struct PersistedRoute: Codable {
        var stops: [StopDraft]
        var index: Int
        var purpose: TripPurpose
        var autoSwitch: Bool
        /// 자동 전환 거리(km). 구버전 저장값에는 없을 수 있어 옵셔널(기본 2km).
        var autoSwitchKm: Double?
        /// 경유지별 자동 전환 거리(km). 구버전 저장값에는 없을 수 있어 옵셔널.
        var autoSwitchKmPerStop: [Double]?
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
                                   autoSwitchKmPerStop: routeAutoSwitchMetersPerStop.map { list -> [Double] in
                                       var kmList: [Double] = []
                                       for meters in list { kmList.append(meters / 1000) }
                                       return kmList
                                   },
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
        routeAutoSwitchMetersPerStop = state.autoSwitchKmPerStop?.map { $0 * 1000 }
        routeGroupId = state.groupId
        routeCurrentSent = state.currentSent
        resetRouteRetryState()
        if !state.currentSent,
           Date().timeIntervalSince(state.savedAt) >= Self.staleUnsentStopAutoRetryMaxAgeSeconds {
            // 오래된 미전송 정차지는 앱 시작·재연결 때 자동으로 다시 보내지 않는다(0.1.18).
            // 표시는 남겨 두고 '경로 취소'나 다시 전송으로만 처리하게 한다.
            routeAutoRetrySuspended = true
            appendLog("진단: 오래된 미전송 정차지 자동 재시도 보류 · \(routeStops[routeIndex].place.name)")
        }
        updateActiveRouteText()
        startLocationForDestination()
        startLiveTicker()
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
    let locationManager = LocationManager()
    let logStore = LogStore()

    private var liveTickerTask: Task<Void, Never>?
    /// 앱이 앞에 떠 있는지(scenePhase != .background). 위치 프로필 계산에 쓴다(0.7.144).
    private var appInForeground = true
    private var lastSampleStaleLogAt: Date?
    private var lastSampleAt: Date?
    /// 백그라운드 유휴 자동 절전(0.2.7).
    /// 차량 BLE 미연결 + 진행 중 경로 아님 상태로 백그라운드에 이 시간(초) 이상 머물면
    /// 위치·BLE 폴링·타이머를 멈춰 배터리를 아낀다(강제 종료가 아니라 복귀 시 즉시 재개).
    private static let backgroundIdleSleepSeconds: TimeInterval = 300
    /// 백그라운드에 있는 동안 유휴 조건을 1초마다 지켜보는 감시 태스크.
    private var backgroundIdleTask: Task<Void, Never>?
    /// 유휴 조건이 시작된 시각. 조건이 깨지면 nil로 되돌려 카운트다운을 취소한다.
    private var backgroundIdleStartedAt: Date?
    /// 자동 절전 상태. true면 위치·BLE 폴링·타이머가 멈춰 있다.
    private(set) var isBackgroundIdleSleeping = false

    init() {
        vin = service.savedVIN ?? ""
        if let data = KeychainStore.load(account: "kakao-rest-key") {
            kakaoKey = String(data: data, encoding: .utf8) ?? ""
        }
        if let data = KeychainStore.load(account: "kakao-native-key") {
            kakaoNativeKey = String(data: data, encoding: .utf8) ?? ""
        }
        service.onStatusChange = { [weak self] status in
            guard let self else { return }
            let text: String
            switch status {
            case .idle: text = "대기 중"
            case .connecting: text = "차량 연결 중..."
            case .pairing: text = "페어링 요청 중... 차량 화면에서 카드키를 대고 승인하세요"
            case .connected: text = "연결됨"
            case .paired: text = "키 등록 완료. 차량과 연결합니다"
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
            // 새로 읽으므로 그대로 쓰면 위치가 최대 15초 낡아 경유지 자동 전환 판정이 늦어진다.
            // 폰 GPS가 살아 있으면 그 좌표로 덮어쓰고, 없거나 오래/부정확할 때만 차량 위치를 쓴다.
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
            // 배터리·주행가능 값이 빠진 샘플(chargeState 누락 등)이 와도 직전 유효값을 유지한다.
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
            // 폰 위치 콜백이 백그라운드에서 멈춰도 BLE 샘플 위치로 자동 전환을 판정한다.
            if let lat = sample.latitude, let lon = sample.longitude {
                self.checkAutoSwitch(
                    location: CLLocation(latitude: lat, longitude: lon), source: "BLE샘플")
            }
        }
        service.onLog = { [weak self] message in
            self?.appendLog(message)
        }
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
                // 좌표·정확도·속도가 직전과 완전히 같으면 재대입하지 않아 불필요한 재렌더를 막는다.
                // 단, 속도 신선도 판정(최근 30초)이 낡지 않도록 25초가 지나면 한 번은 갱신하고,
                // 자동 전환 판정은 새 위치로 그대로 수행한다.
                if let previous = self.lastPhoneLocation,
                   previous.coordinate.latitude == location.coordinate.latitude,
                   previous.coordinate.longitude == location.coordinate.longitude,
                   previous.horizontalAccuracy == location.horizontalAccuracy,
                   previous.speed == location.speed,
                   location.timestamp.timeIntervalSince(previous.timestamp) < 25 {
                    // 같은 위치 재대입 생략
                } else {
                    self.lastPhoneLocation = location
                }
                self.checkAutoSwitch(location: location, source: "폰GPS")
            }
        }
        vehicleName = UserDefaults.standard.string(forKey: "vehicleName") ?? vehicleName
        restoreRouteState()
        // 자동 연결은 autoStartLogging()이 맡는다(설정 토글·방금 중지한 경우를 반영).
    }

    func requestPairing() {
        guard vin.count == 17 else { statusText = "VIN은 17자리여야 합니다"; return }
        service.saveVIN(vin)
        Task { await service.requestPairing(vin: vin, asOwner: pairAsOwner) }
    }

    /// 앱 시작·포그라운드 복귀·단축어(drivelog://start)에서 부른다. 차량 자동 연결용이다.
    /// 설정이 꺼져 있거나 방금 사용자가 '중지'를 누른 직후에는 건너뛴다.
    /// - Parameter forced: 단축어처럼 사용자가 직접 부른 경우에는 설정·중지 억제를 무시한다.
    @discardableResult
    func autoStartLogging(forced: Bool = false) -> Bool {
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
        // 자동 절전 중에 연결을 시작하면 절전을 먼저 풀고 정상 상태로 돌아간다(0.2.7).
        if isBackgroundIdleSleeping { exitBackgroundIdleSleep() }
        if auto { statusText = "자동으로 연결하는 중..." }
        service.saveVIN(vin)
        UserDefaults.standard.set(vehicleName, forKey: "vehicleName")
        UserDefaults.standard.set(true, forKey: "wasLogging")
        locationManager.requestPermission()
        startLiveTicker()
        service.startLogging(vin: vin)
        isLogging = true
        refreshLocationUsage()
        autoStartSuppressedUntil = nil
    }

    /// 연결 중지. 바로 다시 자동 연결되지 않도록 잠깐 억제한다.
    /// - Parameter suppressAutoStart: 차와 멀어져 자동으로 멈출 때는 false — 돌아와 앱을 열면 다시 연결되게.
    private func stopLogging(suppressAutoStart: Bool = true) {
        liveTickerTask?.cancel()
        liveTickerTask = nil
        service.stopLogging()
        if isLogging { isLogging = false }
        if isBLESampleFresh { isBLESampleFresh = false }
        if hasActiveRoute || (!routeStops.isEmpty && !routeCurrentSent) { startLiveTicker() }
        UserDefaults.standard.set(false, forKey: "wasLogging")
        // 연결 중지 뒤에는 위치 프로필을 다시 계산한다: 백그라운드에서는 멈추고,
        // 앞에 떠 있을 때만 거리 표시용 저정밀도(10m)로 남는다(0.7.144).
        refreshLocationUsage()
        if suppressAutoStart {
            autoStartSuppressedUntil = Date().addingTimeInterval(Self.autoStartSuppression)
        }
    }

    /// BLE 샘플 도착과 무관하게 1초마다 경유지 자동 전환·미전송 재시도·샘플 신선도를 판정한다.
    /// 차와 120초 이상 멀어졌으면(샘플 없음 + 경로 없음 + 정지) 백그라운드 연결을 자동으로 멈춘다.
    private func startLiveTicker() {
        liveTickerTask?.cancel()
        liveTickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                // 자동 절전·중지로 취소되면 깨어난 직후 한 번 더 돌지 않고 바로 끝낸다(0.2.7).
                guard !Task.isCancelled else { return }
                guard let self, self.isLogging || self.hasRouteWork else { continue }
                // 위치 콜백이 끊겨도 1초마다 마지막 폰 위치로 자동 전환을 다시 판정한다.
                if let location = self.lastPhoneLocation,
                   Date().timeIntervalSince(location.timestamp) < 30 {
                    self.checkAutoSwitch(location: location, source: "타이머")
                }
                self.retryUnsentRouteStopIfNeeded()
                self.refreshSampleFreshness()
                // 주행·경로·탭 상태가 바뀌면 위치 정밀도 프로필도 1초 안에 맞춘다.
                self.refreshLocationUsage()
                guard self.isLogging, let last = self.lastSampleAt else { continue }
                let stale = Date().timeIntervalSince(last)
                if stale > 10,
                   self.lastSampleStaleLogAt.map({ Date().timeIntervalSince($0) > 30 }) ?? true {
                    self.lastSampleStaleLogAt = Date()
                    self.appendLog("진단: BLE 샘플 \(Int(stale))초째 없음 · 폰 GPS로 자동 전환 판정 중")
                }
                // 차와 완전히 멀어짐: 120초 이상 BLE 샘플 없음 + 경로 없음 + 주행 속도 없음.
                if stale >= 120, !self.hasRouteWork,
                   (self.currentPhoneSpeedMps() ?? 0) < 1.5 {
                    self.appendLog("진단: BLE \(Int(stale))초째 없음·경로 없음 — 자동 연결 중지")
                    self.stopLogging(suppressAutoStart: false)
                }
            }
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
            let places = try await KakaoPlaceSearch.search(keyword: keyword, apiKey: key, near: near, prioritizeIntent: true)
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

    /// 앱의 포그라운드/백그라운드 전환을 반영한다(0.7.144, 0.7.147 보완, 0.2.7 자동 절전).
    /// 백그라운드에서도 연결·경유 경로 진행 중에는 위치 업데이트를 유지하고,
    /// 주차 중이고 연결도 경로도 없을 때만 멈춰 배터리를 아낀다.
    /// 백그라운드로 내려가면 차량 미연결 + 경로 아님 상태를 5분 지켜보다 자동 절전에 들어가고,
    /// 포그라운드로 돌아오면 카운트다운을 취소하고 멈췄던 서비스를 바로 재개한다.
    func handleScenePhase(isForeground: Bool) {
        guard appInForeground != isForeground else { return }
        appInForeground = isForeground
        if isForeground {
            stopBackgroundIdleWatcher(reset: true)
            if isBackgroundIdleSleeping { exitBackgroundIdleSleep() }
        } else {
            startBackgroundIdleWatcher()
        }
        refreshLocationUsage()
    }

    // MARK: - 백그라운드 유휴 자동 절전 (0.2.7)

    /// 백그라운드에 있는 동안 '차량 BLE 미연결 + 진행 중 경로 아님' 상태가 5분 이어지면 자동 절전에 들어간다.
    /// 1초마다 조건을 다시 확인해, BLE가 연결되거나 경로가 생기면 카운트다운을 0으로 되돌린다.
    private func startBackgroundIdleWatcher() {
        backgroundIdleTask?.cancel()
        backgroundIdleStartedAt = nil
        backgroundIdleTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                guard !self.appInForeground, !self.isBackgroundIdleSleeping else { return }
                if self.isBackgroundIdleNow {
                    let started = self.backgroundIdleStartedAt ?? Date()
                    if self.backgroundIdleStartedAt == nil { self.backgroundIdleStartedAt = started }
                    if Date().timeIntervalSince(started) >= Self.backgroundIdleSleepSeconds {
                        self.enterBackgroundIdleSleep()
                        return
                    }
                } else {
                    self.backgroundIdleStartedAt = nil
                }
            }
        }
    }

    /// 유휴 감시 태스크를 멈춘다. reset이 true면 카운트다운 시작 시각도 지운다.
    private func stopBackgroundIdleWatcher(reset: Bool) {
        backgroundIdleTask?.cancel()
        backgroundIdleTask = nil
        if reset { backgroundIdleStartedAt = nil }
    }

    /// 자동 절전 후보(차량 BLE 미연결 + 경로 진행·전송 대기 아님)인지.
    /// 차량에 연결돼 샘플이 살아 있거나 경로 안내·전송 작업이 남아 있으면 절전하지 않는다.
    private var isBackgroundIdleNow: Bool {
        if service.status == .connected || isBLESampleFresh { return false }
        if hasRouteWork || !routeStops.isEmpty { return false }
        return true
    }

    /// 5분 유휴가 확인되면 위치·BLE 폴링·타이머를 멈춘다(앱은 종료하지 않는다).
    private func enterBackgroundIdleSleep() {
        guard !isBackgroundIdleSleeping else { return }
        isBackgroundIdleSleeping = true
        backgroundIdleTask = nil
        backgroundIdleStartedAt = nil
        // 1) 위치 업데이트 중지
        refreshLocationUsage()
        // 2) BLE 폴링·재연결 루프 중지(연결 의도·캐시는 유지해 복귀 시 그대로 재개)
        service.pauseForIdleSleep()
        // 3) 1초 티커 중지
        liveTickerTask?.cancel()
        liveTickerTask = nil
        appendLog("진단: 백그라운드 유휴 5분 경과 · 자동 절전 진입")
    }

    /// 포그라운드 복귀 시 자동 절전을 풀고 멈췄던 서비스를 바로 재개한다.
    private func exitBackgroundIdleSleep() {
        guard isBackgroundIdleSleeping else { return }
        isBackgroundIdleSleeping = false
        service.resumeFromIdleSleep()
        if isLogging || hasRouteWork {
            startLiveTicker()
        }
        refreshLocationUsage()
        appendLog("진단: 자동 절전 해제 · 서비스 재개")
    }

    /// 지금 필요한 위치 정밀도를 계산해 LocationManager에 반영한다.
    /// - 정밀(최고 정확도): 기어 D/R 주행 중 · 경유 경로 진행/전송 재시도 중 ·
    ///   연결 중이면서 주차(P)는 아닌 상태.
    /// - 보통(10m): 앱이 앞에 있을 때. 거리 표시·검색용.
    /// - 꺼짐: 백그라운드에서 주차 중이고 연결도 경로도 없을 때만(위치 업데이트 자체를 멈춘다).
    /// 연결 중이거나 경유 경로가 살아 있으면 백그라운드에서도 위치 업데이트를 끊지 않아
    /// 화면이 꺼져 있어도 경유지 자동 전환이 동작한다.
    func refreshLocationUsage() {
        // 백그라운드 유휴 자동 절전 중에는 위치 업데이트를 완전히 멈춘다(0.2.7).
        if isBackgroundIdleSleeping {
            locationManager.configure(active: false, highAccuracy: false)
            return
        }
        let gearDriving = isBLESampleFresh && (lastSample?.gear.isDriving ?? false)
        let parkedSample = lastSample?.gear == .park
        // 앱이 백그라운드로 내려가도 위치 업데이트를 유지해야 하는 상태.
        let keepInBackground = isLogging || gearDriving || hasRouteWork || !routeStops.isEmpty
        let high = gearDriving || hasRouteWork || !routeStops.isEmpty
            || (isLogging && !parkedSample)
        let active = high || keepInBackground || appInForeground
        // 저정밀 대기 상태에서의 자동 일시정지는 앱이 앞에 있을 때만 허용한다.
        // 백그라운드 유지 중에는 iOS가 앱을 잠들게 두지 않도록 끈다.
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
                   autoSwitchKm: Double = DriveSettings.waypointAutoSwitchKm,
                   autoSwitchKmPerStop: [Double]? = nil) {
        routeGeneration += 1
        routeStops = waypoints + [final]
        routeIndex = 0
        // 정차지 중 하나라도 업무용을 켰으면 경로 전체가 업무용이다.
        routePurpose = routeStops.contains(where: \.businessOn) ? .business : purpose
        routeAutoSwitch = autoSwitch
        // 출퇴근 즐겨찾기는 1~5km(0.7.154), 목적지 화면 슬라이더는 2~10km라서 하한을 1km로 둔다.
        routeAutoSwitchMeters = min(max(autoSwitchKm, 1), 10) * 1000
        // 경유지별로 다른 자동 전환 거리가 오면 정차지 순서대로 저장한다(혼합 도로 방어).
        if let list = autoSwitchKmPerStop {
            var metersList: [Double] = []
            for km in list { metersList.append(min(max(km, 1), 10) * 1000) }
            routeAutoSwitchMetersPerStop = metersList
        } else {
            routeAutoSwitchMetersPerStop = nil
        }
        routeGroupId = UUID()
        routeCurrentSent = false
        lastRouteSendAttemptAt = nil
        resetRouteRetryState()
        saveRouteState()
        startLocationForDestination()
        startLiveTicker()
        appendLog("진단: 경유 경로 시작 · 정차지 \(routeStops.count)개 · 자동전환=\(autoSwitch) (\(Self.kmText(routeAutoSwitchMeters)) 전)\(isBatchRoute ? " · 일괄 전송" : "")")
        if isBatchRoute {
            sendBatchStops()
        } else {
            sendCurrentStop()
        }
    }

    /// 정차지 index에 적용되는 자동 전환 거리(m). 경유지별 값이 있으면 그 값을, 없으면 공통 값을 쓴다.
    private func switchMeters(at index: Int) -> Double {
        if let list = routeAutoSwitchMetersPerStop, index >= 0, index < list.count {
            return list[index]
        }
        return routeAutoSwitchMeters
    }

    /// 현재 향하는 정차지에 적용되는 자동 전환 거리(m).
    private var currentSwitchMeters: Double { switchMeters(at: routeIndex) }

    func sendNextStop() {
        // 전송 중에 자동 전환과 버튼이 겹쳐 두 번 보내면 routeIndex가 건너뛰어
        // 엉뚱한 목적지가 나가므로, 보내는 중이면 무시한다.
        guard hasActiveRoute, !isSendingDestination else { return }
        routeIndex += 1
        resetRouteRetryState()
        if isBatchRoute {
            // 일괄 전송 모드: 차에는 이미 경유지+최종 목적지가 모두 들어가 있다.
            // BLE 재전송 없이 앱 안내와 상태만 다음 정차지로 바로 넘긴다.
            routeCurrentSent = true
            saveRouteState()
            recordSend(stop: routeStops[routeIndex], index: routeIndex, total: routeStops.count)
            updateActiveRouteText()
                destinationStatus = "\(routeStops[routeIndex].place.name) 안내로 전환했어요 (차량 경로는 그대로)"
            service.onLog?("일괄 전송 모드: 버튼으로 앱 안내만 \(routeIndex + 1)/\(routeStops.count) \(routeStops[routeIndex].place.name)(으)로 전환")
            return
        }
        routeCurrentSent = false
        saveRouteState()
        sendCurrentStop()
    }

    func cancelRoute() {
        routeGeneration += 1
        if isSendingDestination { isSendingDestination = false }
        routeStops = []
        routeIndex = 0
        routeCurrentSent = false
        resetRouteRetryState()
        saveRouteState()
        if !activeRouteText.isEmpty { activeRouteText = "" }
        if destinationStatus != "경로를 취소했어요" { destinationStatus = "경로를 취소했어요" }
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
            defer {
                // 성공·실패·세대 변경 어느 경로로 끝나도(시간 초과로 정리될 때도) 이 세대의
                // '전송 중' 표시는 여기서 반드시 끈다(0.7.179).
                if generation == routeGeneration {
                    isSendingDestination = false
                    updateActiveRouteText()
                }
            }
            do {
                try await service.sendDestination(vin: vin, place: stop.place)
                // 그 사이 새 목적지를 보냈으면 옛 전송 완료가 새 상태를 덮지 않는다.
                guard generation == routeGeneration else { return }
                routeCurrentSent = true
                saveRouteState()
                recordSend(stop: stop, index: index, total: total)
                        if index < total - 1 {
                    destinationStatus = routeAutoSwitch
                        ? "\(stop.place.name) 전송 완료. \(Self.kmText(switchMeters(at: index))) 전에 다음 목적지를 자동 전송해요"
                        : "\(stop.place.name) 전송 완료."
                } else {
                    destinationStatus = "\(stop.place.name) 전송 완료"
                    routeStops = []
                    routeIndex = 0
                    routeCurrentSent = false
                    saveRouteState()
                    if !activeRouteText.isEmpty { activeRouteText = "" }
                }
            } catch {
                guard generation == routeGeneration else { return }
                // 실패해도 경로는 버리지 않는다. 다만 자동 재시도는 차량이 연결돼 있을
                // 때만, 실패 후 20초 간격으로 최대 2회까지만 한다(0.1.18).
                let suspended = registerRouteSendFailure(generation: generation, name: stop.place.name)
                if suspended {
                    destinationStatus = "\(stop.place.name) 전송 실패 — 자동 재시도를 멈췄어요. 차량 연결을 확인한 뒤 다시 보내 주세요"
                    service.onLog?("목적지 BLE 전송 실패: \(error.localizedDescription) · \(stop.place.name)")
                } else {
                    destinationStatus = "전송 실패(자동 재시도 예정): \(error.localizedDescription)"
                    service.onLog?("목적지 BLE 전송 실패: \(error.localizedDescription) · 20초 후 재시도")
                }
            }
        }
        scheduleDestinationSendTimeout(generation: generation, name: stop.place.name)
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
            defer {
                // 성공·실패·세대 변경 어느 경로로 끝나도(시간 초과로 정리될 때도) 이 세대의
                // '전송 중' 표시는 여기서 반드시 끈다(0.7.179).
                if generation == routeGeneration {
                    isSendingDestination = false
                    updateActiveRouteText()
                }
            }
            do {
                try await service.sendDestinations(vin: vin, places: stops.map(\.place))
                guard generation == routeGeneration else { return }
                routeCurrentSent = true
                saveRouteState()
                recordSend(stop: stops[0], index: 0, total: total)
                        destinationStatus = "경유지 \(total - 1)곳과 최종 목적지를 한 번에 전송했어요. \(stops[0].place.name) 도착하면 다음 목적지 안내로 자동 전환돼요"
            } catch {
                guard generation == routeGeneration else { return }
                let suspended = registerRouteSendFailure(generation: generation, name: stops[0].place.name)
                if suspended {
                    destinationStatus = "\(stops[0].place.name) 전송 실패 — 자동 재시도를 멈췄어요. 차량 연결을 확인한 뒤 다시 보내 주세요"
                    service.onLog?("목적지 BLE 일괄 전송 실패: \(error.localizedDescription) · \(stops[0].place.name)")
                } else {
                    destinationStatus = "전송 실패(자동 재시도 예정): \(error.localizedDescription)"
                    service.onLog?("목적지 BLE 일괄 전송 실패: \(error.localizedDescription) · 20초 후 재시도")
                }
            }
        }
        scheduleDestinationSendTimeout(generation: generation, name: stops[0].place.name)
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
        text += routeAutoSwitch ? " · \(Self.kmText(currentSwitchMeters)) 전 자동 전환" : " · 일괄 전송(도착 시 자동 전환)"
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
            // 앱 routeIndex만 다음 정차지로 넘겨 상태 표시를 차량 내비와 맞춘다.
            if meters <= Self.batchWaypointArrivalMeters {
                advanceBatchStop(meters: meters, source: source)
            }
            return
        }
        let threshold = currentSwitchMeters
        if meters <= threshold {
            service.onLog?("경유지 \(Self.kmText(threshold)) 이내 (\(Int(meters))m · \(source)), 다음 목적지 자동 전송")
            sendNextStop()
        }
    }

    /// 일괄 전송 모드에서 경유지 도착 시 차량 BLE 재전송 없이 앱 안내만 다음 정차지로 넘긴다.
    private func advanceBatchStop(meters: Double, source: String) {
        guard hasActiveRoute, !routeAutoSwitch else { return }
        let completed = routeStops[routeIndex]
        routeIndex += 1
        routeCurrentSent = true
        resetRouteRetryState()
        saveRouteState()
        let stop = routeStops[routeIndex]
        let index = routeIndex
        let total = routeStops.count
        service.onLog?("경유지 도착(\(Int(meters))m · \(source)) — 차량 재전송 없이 앱 안내를 \(index + 1)/\(total) \(stop.place.name)(으)로 전환 (\(completed.place.name) 경유)")
        recordSend(stop: stop, index: index, total: total)
        updateActiveRouteText()
    }

    /// 자동 전환 거리를 화면·로그 문구에 쓰이는 짧은 문자열로 만든다(2km·3.5km).
    static func kmText(_ meters: Double) -> String {
        let km = meters / 1000
        if abs(km - km.rounded()) < 0.01 { return "\(Int(km.rounded()))km" }
        return String(format: "%.1fkm", km)
    }

    /// 목적지 BLE 전송 응답을 기다리는 최대 시간(초). 차량 연결이 끊긴 채 응답이 오지 않아도
    /// isSendingDestination이 잠긴 채 남지 않도록 이 시간 뒤 시간 초과로 정리한다(0.7.179).
    private static let destinationSendTimeoutSeconds: TimeInterval = 25

    /// 전송 응답이 제한 시간 안에 끝나지 않으면 '전송 중' 표시를 내리고 실패로 정리한다(0.7.179).
    /// 늦게 끝날 수 있는 원래 전송 Task의 결과는 세대(routeGeneration)를 올려 무시한다.
    private func scheduleDestinationSendTimeout(generation: Int, name: String) {
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.destinationSendTimeoutSeconds * 1_000_000_000))
            guard let self, !Task.isCancelled else { return }
            guard self.routeGeneration == generation, self.isSendingDestination else { return }
            self.service.onLog?("목적지 BLE 전송 시간 초과(\(Int(Self.destinationSendTimeoutSeconds))초) · 응답 없음 · \(name)")
            // 워치독 발동도 실패 1회로 집계해, 시간 초과 → 즉시 재시도 무한 루프를 막는다(0.1.18).
            let suspended = self.registerRouteSendFailure(generation: generation, name: name)
            self.routeGeneration += 1
            self.isSendingDestination = false
            self.destinationStatus = suspended
                ? "\(name) 전송 실패 — 자동 재시도를 멈췄어요. 차량 연결을 확인한 뒤 다시 보내 주세요"
                : "전송 실패(차량 응답 시간 초과): 차량 연결을 확인하세요"
            self.updateActiveRouteText()
        }
    }

    /// 새 정차지·새 경로를 보낼 때 자동 재시도 횟수와 중단 상태를 초기화한다(0.1.18).
    private func resetRouteRetryState() {
        routeRetryKey = currentRouteRetryKey
        routeAutoRetryCount = 0
        routeAutoRetrySuspended = false
        lastRouteSendFailureAt = nil
        routeRetryBlockedLogKey = nil
    }

    /// 전송 실패·시간 초과를 한 번만 집계한다. 같은 정차지를 최대 2회까지 자동
    /// 재시도한 뒤에도 실패하면 자동 재시도를 멈추고 대기 상태만 남긴다(0.1.18).
    /// - Returns: 자동 재시도를 멈췄으면 true.
    @discardableResult
    private func registerRouteSendFailure(generation: Int, name: String) -> Bool {
        guard generation == routeGeneration else { return routeAutoRetrySuspended }
        lastRouteSendAttemptAt = Date()
        lastRouteSendFailureAt = Date()
        routeCurrentSent = false
        saveRouteState()
        guard routeAutoRetryCount >= Self.maxDestinationAutoRetries else { return false }
        let alreadySuspended = routeAutoRetrySuspended
        routeAutoRetrySuspended = true
        if !alreadySuspended {
            service.onLog?("진단: 미전송 정차지 자동 재시도 중단(\(Self.maxDestinationAutoRetries)회 실패) · \(name)")
        }
        return true
    }

    /// 현재 정차지 전송이 실패한 상태면 자동으로 다시 보낸다(0.1.18).
    /// - 차량이 BLE로 연결(.connected)돼 있을 때만 시도한다. 연결이 끊겨 있으면
    ///   25초 타임아웃을 반복하지 않고 연결이 돌아올 때까지 보류한다.
    /// - 같은 정차지는 최대 2회까지만 자동 재시도하고, 실패 후에는 20초 이상 기다린다.
    private func retryUnsentRouteStopIfNeeded() {
        guard !routeStops.isEmpty, routeIndex < routeStops.count,
              !routeCurrentSent, !isSendingDestination else { return }
        let key = currentRouteRetryKey
        if routeRetryKey != key {
            routeRetryKey = key
            routeAutoRetryCount = 0
            routeAutoRetrySuspended = false
            lastRouteSendFailureAt = nil
            routeRetryBlockedLogKey = nil
        }
        guard !routeAutoRetrySuspended else { return }
        let name = routeStops[routeIndex].place.name
        guard service.status == .connected else {
            if routeRetryBlockedLogKey != key {
                routeRetryBlockedLogKey = key
                appendLog("진단: 미전송 정차지 자동 재시도 보류 · 차량 미연결 · \(name)")
            }
            return
        }
        guard routeAutoRetryCount < Self.maxDestinationAutoRetries else {
            routeAutoRetrySuspended = true
            service.onLog?("진단: 미전송 정차지 자동 재시도 중단(\(Self.maxDestinationAutoRetries)회 실패) · \(name)")
            return
        }
        if let failedAt = lastRouteSendFailureAt,
           Date().timeIntervalSince(failedAt) < Self.destinationRetryCooldownSeconds { return }
        if let last = lastRouteSendAttemptAt,
           Date().timeIntervalSince(last) < Self.destinationRetryCooldownSeconds { return }
        routeAutoRetryCount += 1
        appendLog("진단: 미전송 정차지 재시도 · \(routeIndex + 1)/\(routeStops.count) \(name)\(isBatchRoute ? " (일괄)" : "") · \(routeAutoRetryCount)/\(Self.maxDestinationAutoRetries)")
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
            clientName: stop.effectiveClientName,
            isAutoRouteWaypoint: stop.isAutoRouteWaypoint
        )
        // 추가와 100개 제한을 한 번의 대입으로 끝내 @Published 전파와 정렬 캐시
        // 무효화가 두 번 일어나지 않게 한다. 최종 배열은 기존과 같다.
        var records = sendRecords
        records.append(record)
        if records.count > 100 {
            records = Array(records.sorted { $0.sentAt < $1.sentAt }.suffix(100))
        }
        sendRecords = records
        Self.saveSendRecords(sendRecords)
    }

    var sendRecordsDescending: [SendRecord] {
        if let cached = cachedSendRecordsDescending { return cached }
        let sorted = sendRecords.sorted { $0.sentAt > $1.sentAt }
        cachedSendRecordsDescending = sorted
        return sorted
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

    /// 최근 전송 목록용. 집/회사는 처음부터 넣지 않는다.
    /// 0.1.26: 같은 목적지는 가장 최근 1개만 남기고 최대 20개까지 보여 준다.
    /// 0.2.3: 카카오 추천경로로 자동으로 잡은 경유지는 최근 전송에 보이지 않는다.
    /// (구버전 저장 기록은 이름이 `추천경로 경유지`로 시작하는 경유지도 함께 거른다.)
    var recentSendRecords: [SendRecord] {
        if let cached = cachedRecentSendRecords { return cached }
        let places = sendRecordsDescending.filter {
            $0.kind == .place
                && $0.isAutoRouteWaypoint != true
                && !($0.isWaypoint && $0.placeName.hasPrefix("추천경로 경유지"))
        }
        var seen = Set<String>()
        var result: [SendRecord] = []
        for record in places {
            let key = Self.sendRecordDedupeKey(record)
            guard seen.insert(key).inserted else { continue }
            result.append(record)
            if result.count >= 20 { break }
        }
        cachedRecentSendRecords = result
        return result
    }

    /// 최근 전송 목록에서 같은 목적지를 판별하는 키(0.1.26).
    /// 이름은 trim·공백 축약·소문자로 정규화하고, 주소는 trim한 도로명(없으면 지번)을 쓴다.
    /// 주소가 비어 있으면 좌표를 소수 4자리(약 10m)로 반올림해 대신한다.
    private static func sendRecordDedupeKey(_ record: SendRecord) -> String {
        let name = record.placeName
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
        let road = record.roadAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let lot = record.lotAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = road.isEmpty ? lot : road
        let place = address.isEmpty
            ? String(format: "%.4f,%.4f", record.latitude, record.longitude)
            : address
        return "\(name)|\(place)"
    }

    /// 최근 전송 목록에서 지운다. 화면의 중복 제거는 표시용이라 내부 `sendRecords`는 그대로 두고
    /// 해당 id만 지운다.
    func deleteSendRecord(id: UUID) {
        // 지울 기록이 없으면 재대입(@Published 전파)과 재저장을 모두 생략한다.
        guard sendRecords.contains(where: { $0.id == id }) else { return }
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

    func resetKey() {
        guard !isLogging else { statusText = "연결을 먼저 중지하세요"; return }
        service.resetKey()
        statusText = "키를 지웠습니다. 차량에서도 키를 삭제하고 다시 페어링하세요"
    }

    /// 다른 화면(추천경로 등)에서도 진단 로그 한 줄을 남길 수 있게 공개한다.
    func appendLog(_ message: String) {
        logStore.add(message)
    }

}
