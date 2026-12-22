import Foundation
import SwiftUI

// MARK: - 차계부 데이터 모델
// 공간(테슬라 차계부 허브) 주행 기록 탭의 규칙을 그대로 옮겼다.
// - 업무용 구간만 차계부에 들어간다.
// - 거래처만 거래처 칸에 이름이 들어가고, 단순 경유·집·회사는 거리만 포함된다.
// - 거래처주행거리 = 출발부터 첫 거래처 도착까지, 도착지주행거리 = 그 뒤부터 집/회사 복귀까지.
// - 집/회사로 복귀하지 않은 날은 최종도착지와 도착지주행거리를 비운다.
// - 사용자가 직접 바꾼 구간/행은 자동 연결·자동 등록이 덮어쓰지 않는다.

/// 구간 구분은 업무용/개인용 두 가지만 쓴다. 미분류는 없앴다.
/// 예전 저장 데이터의 "unclassified"는 개인용(차계부 제외)으로 읽어 데이터가 깨지지 않게 한다.
enum LegPurpose: String, CaseIterable {
    case business
    case personal
    var label: String {
        switch self {
        case .business: return "업무용"
        case .personal: return "개인용"
        }
    }
    var csvLabel: String {
        switch self {
        case .business: return "업무"
        case .personal: return "개인"
        }
    }
}

extension LegPurpose: Codable {
    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = raw == LegPurpose.business.rawValue ? .business : .personal
    }
    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct LogbookLeg: Identifiable, Codable, Equatable {
    var id = UUID()
    var vehicleName: String = "모델Y"
    var startAt: Date
    var endAt: Date
    var fromName: String
    var toName: String
    var fromLatitude: Double?
    var fromLongitude: Double?
    var toLatitude: Double?
    var toLongitude: Double?
    var distanceKm: Double
    var purpose: LegPurpose = .personal
    /// 거래처 여부. nil이면 아직 정해지지 않음.
    var isClient: Bool?
    var clientName: String = ""
    var included: Bool = true
    var userEdited: Bool = false
    var mergedGroupId: UUID?
    /// "app" = 자체 기록, "import" = 기존 CSV 가져오기
    var source: String = "app"

    var dateKey: String { LogbookStore.dateKey(for: startAt) }
    var isHomeOrCompanyArrival: Bool {
        let name = LogbookStore.normalizedPlaceName(toName)
        return name == "집" || name == "사무실"
    }
    var isHomeOrCompanyDeparture: Bool {
        let name = LogbookStore.normalizedPlaceName(fromName)
        return name == "집" || name == "사무실"
    }
    /// 차계부 계산에서 거래처로 볼지. 화면의 거래처/단순 경유 선택은
    /// isClient가 nil이어도 '거래처'로 표시되므로(clientBinding 기본값),
    /// 업무용·포함 구간의 nil은 거래처로 계산해야 표시와 결과가 일치한다.
    /// 단순 경유로 명시한 false만 거래처에서 뺀다.
    var isClientForLogbook: Bool {
        isClient ?? (purpose == .business && included)
    }
    /// 거래처로 볼 장소 이름. 집/회사로 돌아오는 구간은 출발지가 거래처이고
    /// 집/회사는 최종도착지다. 그 외 구간은 도착지가 거래처다.
    var clientPlaceName: String {
        let stored = clientName.trimmingCharacters(in: .whitespaces)
        let normalizedStored = LogbookStore.normalizedPlaceName(stored)
        if !stored.isEmpty, normalizedStored != "집", normalizedStored != "사무실" {
            return stored
        }
        return LogbookStore.normalizedPlaceName(
            isHomeOrCompanyArrival ? fromName : toName)
    }
}

struct DayLog: Identifiable, Codable, Equatable {
    var id = UUID()
    var dateKey: String          // yyyy-MM-dd
    var departure: String
    var clients: [String]        // 최대 3개
    var clientKm: Int?
    var destName: String         // 집 / 사무실 / ""
    var destKm: Int?
    var confirmed: Bool = false
    var userEdited: Bool = false

    var routeText: String {
        var parts = [departure]
        parts.append(contentsOf: clients.filter { !$0.isEmpty })
        if !destName.isEmpty { parts.append(destName) }
        return parts.joined(separator: " → ")
    }
    var totalKm: Int? {
        guard let clientKm else { return nil }
        return clientKm + (destKm ?? 0)
    }
}

private struct LogbookState: Codable {
    var legs: [LogbookLeg] = []
    var dayLogs: [DayLog] = []
}

// MARK: - 저장소와 로직

@MainActor
final class LogbookStore: ObservableObject {
    @Published var legs: [LogbookLeg] = []
    @Published var dayLogs: [DayLog] = []
    @Published var statusText: String = ""
    /// 분류·수정·확정·삭제가 일어날 때 날짜키와 함께 알린다(드라이브 백업 트리거).
    var onMutate: ((String?) -> Void)?

    private let stateURL: URL

    init() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        stateURL = documents.appendingPathComponent("logbook-state.json")
        load()
        let migrated = migrateStoredData()
        seedBundledBaseIfNeeded()
        seedWorkbookRowsIfNeeded()
        // 앱 시작 시 기존 구간 기준으로 외근 기록을 재계산·병합한다.
        // 수동으로 넣은 출발지·거래처명은 보존하고, 비어 있는
        // 최종도착지·거리만 채운다(예: 수동 초안에 집 복귀 구간이 붙은 경우).
        if migrated || autoRegisterAll() { save() }
    }

    /// 앱에 함께 넣은 2026-12 베이스 CSV를 한 번만 반영한다.
    /// 이미 있는 구간(같은 날짜·시작 2분 이내·거리 0.2km 이내)은 건너뛰어 중복되지 않는다.
    private func seedBundledBaseIfNeeded() {
        let key = "logbookBaseSeed.base-2026-12"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard let url = Bundle.main.url(forResource: "base-2026-12", withExtension: "csv"),
              let data = try? Data(contentsOf: url) else { return }
        do {
            let added = try importCSV(data: data)
            UserDefaults.standard.set(true, forKey: key)
            if added > 0 {
                statusText = "기존 주행기록 \(added)건을 불러왔어요"
            }
        } catch {
            // 베이스 파일을 못 읽어도 앱 기록은 계속 동작해야 한다.
        }
    }

    /// 엑셀 양식에 이미 적혀 있는 외근 기록(예: 12/1·12/7)을 앱 목록에도 한 번 불러온다.
    /// CSV에는 없는 수동 행이라 구간만으로는 복원되지 않는다. 이미 있는 날짜는 건드리지 않는다.
    private func seedWorkbookRowsIfNeeded() {
        let key = "logbookWorkbookSeed.2026-12.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        guard let url = Bundle.main.url(forResource: "logbook-template", withExtension: "xlsx"),
              let data = try? Data(contentsOf: url),
              let rows = try? LogbookWorkbook.readRows(template: data, year: 2026, month: 12) else { return }
        var added = 0
        for row in rows {
            let dateKey = String(format: "2026-12-%02d", row.day)
            guard !dayLogs.contains(where: { $0.dateKey == dateKey }) else { continue }
            dayLogs.append(DayLog(dateKey: dateKey, departure: row.departure,
                                  clients: row.clients, clientKm: row.clientKm,
                                  destName: row.destName, destKm: row.destKm,
                                  confirmed: true, userEdited: true))
            added += 1
        }
        dayLogs.sort { $0.dateKey < $1.dateKey }
        UserDefaults.standard.set(true, forKey: key)
        if added > 0 { save() }
    }

    // MARK: 날짜/이름 유틸

    nonisolated static func dateKey(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func monthKey(year: Int, month: Int) -> String {
        String(format: "%04d-%02d", year, month)
    }

    /// 공간 표기를 맞춘다. 집 -> 집, 회사 -> 사무실.
    nonisolated static func normalizedPlaceName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        switch trimmed {
        case "집": return "집"
        case "회사": return "사무실"
        default: return trimmed
        }
    }

    static func distanceMeters(lat1: Double, lon1: Double, lat2: Double, lon2: Double) -> Double {
        let earth = 6371000.0
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1 * .pi / 180) * cos(lat2 * .pi / 180) * sin(dLon / 2) * sin(dLon / 2)
        return earth * 2 * atan2(sqrt(a), sqrt(1 - a))
    }

    private func load() {
        guard let data = try? Data(contentsOf: stateURL),
              let state = try? JSONDecoder().decode(LogbookState.self, from: data) else { return }
        legs = state.legs
        dayLogs = state.dayLogs
    }

    /// 예전 버전이 저장한 데이터를 현재 규칙으로 바로잡는다.
    /// - 업체명/거래처명에 집·사무실이 잘못 들어간 구간은 출발지로 교체
    /// - 업무용·포함인데 거래처 여부가 nil인 구간은 화면 표시(거래처)와 맞춰 true로 확정
    /// - 같은 날짜 외근 기록이 중복 저장돼 있으면 한 행으로 병합(빈 칸 채우기)
    /// 반환값은 바뀐 게 있는지 여부.
    @discardableResult
    private func migrateStoredData() -> Bool {
        var changed = false
        for index in legs.indices {
            var leg = legs[index]
            let from = Self.normalizedPlaceName(leg.fromName)
            let to = Self.normalizedPlaceName(leg.toName)
            if from != leg.fromName { leg.fromName = from; changed = true }
            if to != leg.toName { leg.toName = to; changed = true }
            if leg.purpose == .business, leg.included, leg.isClient == nil {
                leg.isClient = true
                changed = true
            }
            if leg.isClient == true {
                let fixed = leg.clientPlaceName
                if fixed != leg.clientName {
                    leg.clientName = fixed
                    changed = true
                }
            }
            legs[index] = leg
        }
        // 날짜별 외근 기록 중복 제거: 수동/확정 행을 기준으로 빈 칸만 채운다.
        var byDate: [String: DayLog] = [:]
        var order: [String] = []
        for dayLog in dayLogs {
            guard var base = byDate[dayLog.dateKey] else {
                byDate[dayLog.dateKey] = dayLog
                order.append(dayLog.dateKey)
                continue
            }
            changed = true
            // 수동 입력·확정된 행의 이름이 우선이다.
            let preferNew = (dayLog.userEdited || dayLog.confirmed)
                && !(base.userEdited || base.confirmed)
            if preferNew {
                var swapped = dayLog
                swapped.id = base.id
                base = swapped
            }
            if base.departure.trimmingCharacters(in: .whitespaces).isEmpty {
                base.departure = dayLog.departure
            }
            if base.clients.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                base.clients = dayLog.clients
            }
            if base.clientKm == nil { base.clientKm = dayLog.clientKm }
            if base.destName.trimmingCharacters(in: .whitespaces).isEmpty {
                base.destName = dayLog.destName
            }
            if base.destKm == nil { base.destKm = dayLog.destKm }
            base.confirmed = base.confirmed || dayLog.confirmed
            base.userEdited = base.userEdited || dayLog.userEdited
            byDate[dayLog.dateKey] = base
        }
        if changed {
            dayLogs = order.compactMap { byDate[$0] }.sorted { $0.dateKey < $1.dateKey }
        }
        return changed
    }

    func save() {
        let state = LogbookState(legs: legs, dayLogs: dayLogs)
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateURL, options: .atomic)
        }
    }

    // MARK: 자체 기록 구간 동기화 + 전송 기록 자동 연결

    /// 앱이 기록한 구간을 차계부 구간으로 가져오고, 전송 기록과 맞춰 분류를 자동 적용한다.
    /// TesDrive는 쓰지 않는다. 중복 구간(같은 날짜, 시작 2분 이내, 거리 0.2km 이내)은 합치지 않고 건너뛴다.
    @discardableResult
    func sync(appLegs: [TripLeg], sends: [SendRecord],
              home: DestinationPlace?, company: DestinationPlace?) -> Int {
        var added = 0
        for appLeg in appLegs.sorted(by: { $0.startAt < $1.startAt }) {
            let duplicate = legs.contains { leg in
                leg.dateKey == Self.dateKey(for: appLeg.startAt)
                    && abs(leg.startAt.timeIntervalSince(appLeg.startAt)) <= 120
                    && abs(leg.distanceKm - appLeg.distanceKm) <= 0.2
            }
            if duplicate { continue }
            let fromName = resolveName(latitude: appLeg.startLatitude, longitude: appLeg.startLongitude,
                                       sends: sends, home: home, company: company)
            let toName = resolveName(latitude: appLeg.endLatitude, longitude: appLeg.endLongitude,
                                     sends: sends, home: home, company: company)
            legs.append(LogbookLeg(
                vehicleName: appLeg.vehicleName,
                startAt: appLeg.startAt, endAt: appLeg.endAt,
                fromName: fromName, toName: toName,
                fromLatitude: appLeg.startLatitude, fromLongitude: appLeg.startLongitude,
                toLatitude: appLeg.endLatitude, toLongitude: appLeg.endLongitude,
                distanceKm: appLeg.distanceKm, included: false, source: "app"))
            added += 1
        }
        legs.sort { $0.startAt < $1.startAt }
        autoLink(sends: sends)
        autoRegisterAll()
        save()
        return added
    }

    private func resolveName(latitude: Double?, longitude: Double?,
                             sends: [SendRecord],
                             home: DestinationPlace?, company: DestinationPlace?) -> String {
        guard let latitude, let longitude else { return "위치 미상" }
        if let home, Self.distanceMeters(lat1: latitude, lon1: longitude,
                                         lat2: home.latitude, lon2: home.longitude) <= 1500 {
            return "집"
        }
        if let company, Self.distanceMeters(lat1: latitude, lon1: longitude,
                                            lat2: company.latitude, lon2: company.longitude) <= 1500 {
            return "사무실"
        }
        // 전송 기록 중 가장 가까운 도착지 이름
        var best: (name: String, meters: Double)?
        for send in sends {
            let meters = Self.distanceMeters(lat1: latitude, lon1: longitude,
                                             lat2: send.latitude, lon2: send.longitude)
            if meters <= 2000, best == nil || meters < best!.meters {
                best = (send.placeName, meters)
            }
        }
        if let best { return Self.normalizedPlaceName(best.name) }
        return String(format: "%.2f, %.2f", latitude, longitude)
    }

    /// 전송 때 고른 업무용/개인용·거래처 여부를 구간에 자동 적용한다.
    /// 같은 날짜, 전송 후 구간 종료, 도착 좌표 2km 이내 또는 이름 일치면 확정 연결.
    func autoLink(sends: [SendRecord]) {
        for index in legs.indices {
            if legs[index].userEdited { continue }
            let leg = legs[index]
            let candidates = sends.filter { send in
                Self.dateKey(for: send.sentAt) == leg.dateKey
                    && send.sentAt <= leg.endAt
                    && send.sentAt >= leg.startAt.addingTimeInterval(-4 * 3600)
            }
            var matched: SendRecord?
            for send in candidates.sorted(by: { $0.sentAt > $1.sentAt }) {
                if let lat = leg.toLatitude, let lon = leg.toLongitude {
                    let meters = Self.distanceMeters(lat1: lat, lon1: lon,
                                                     lat2: send.latitude, lon2: send.longitude)
                    if meters <= 2000 { matched = send; break }
                }
                if Self.normalizedPlaceName(send.placeName) == Self.normalizedPlaceName(leg.toName)
                    || (send.kind == .home && Self.normalizedPlaceName(leg.toName) == "집")
                    || (send.kind == .company && Self.normalizedPlaceName(leg.toName) == "사무실") {
                    matched = send; break
                }
            }
            guard let send = matched else { continue }
            legs[index].purpose = send.purpose == .business ? .business : .personal
            legs[index].included = send.purpose == .business
            if send.kind == .place {
                legs[index].isClient = send.isClient
                legs[index].clientName = send.isClient ? send.clientName : ""
                if legs[index].toName.contains(",") {
                    legs[index].toName = Self.normalizedPlaceName(send.placeName)
                }
            } else {
                legs[index].isClient = false
                legs[index].clientName = ""
            }
        }
    }

    // MARK: 구간 편집

    func updateLeg(_ leg: LogbookLeg) {
        guard let index = legs.firstIndex(where: { $0.id == leg.id }) else { return }
        var edited = leg
        edited.userEdited = true
        // 집/회사 복귀 구간에서 거래처명이 집/회사로 잘못 저장돼 있으면 출발지로 바로잡는다.
        if edited.isClient == true {
            edited.clientName = edited.clientPlaceName
        }
        // 업무용으로 바꾸면 포함, 개인용으로 바꾸면 제외가 기본이다.
        if edited.purpose == .business { edited.included = true }
        if edited.purpose == .personal { edited.included = false }
        legs[index] = edited
        autoRegister(dateKey: edited.dateKey)
        save()
        onMutate?(edited.dateKey)
    }

    func deleteLeg(id: UUID) {
        let dateKey = legs.first(where: { $0.id == id })?.dateKey
        legs.removeAll { $0.id == id }
        save()
        onMutate?(dateKey)
    }

    /// 중간 정차로 쪼개진 구간들을 하나로 합친다. 계산과 CSV에서 한 구간으로 취급한다.
    func mergeLegs(ids: Set<UUID>) {
        guard ids.count >= 2 else { return }
        let groupId = UUID()
        for index in legs.indices where ids.contains(legs[index].id) {
            legs[index].mergedGroupId = groupId
        }
        save()
        onMutate?(legs.first(where: { ids.contains($0.id) })?.dateKey)
    }

    func unmergeLeg(id: UUID) {
        guard let groupId = legs.first(where: { $0.id == id })?.mergedGroupId else { return }
        for index in legs.indices where legs[index].mergedGroupId == groupId {
            legs[index].mergedGroupId = nil
        }
        save()
        onMutate?(nil)
    }

    /// 합친 구간을 하나로 접은 목록. 계산/CSV용.
    func effectiveLegs(_ source: [LogbookLeg]) -> [LogbookLeg] {
        var result: [LogbookLeg] = []
        var seenGroups = Set<UUID>()
        for leg in source.sorted(by: { $0.startAt < $1.startAt }) {
            guard let groupId = leg.mergedGroupId else {
                result.append(leg)
                continue
            }
            if seenGroups.contains(groupId) { continue }
            seenGroups.insert(groupId)
            let group = source.filter { $0.mergedGroupId == groupId }
                .sorted { $0.startAt < $1.startAt }
            guard let first = group.first, let last = group.last else { continue }
            var merged = first
            merged.endAt = last.endAt
            merged.toName = last.toName
            merged.toLatitude = last.toLatitude
            merged.toLongitude = last.toLongitude
            merged.distanceKm = group.reduce(0) { $0 + $1.distanceKm }
            if let clientLeg = group.first(where: { $0.isClient == true }) {
                merged.isClient = true
                merged.clientName = clientLeg.clientName
            }
            result.append(merged)
        }
        return result.sorted { $0.startAt < $1.startAt }
    }

    func legs(year: Int, month: Int) -> [LogbookLeg] {
        let prefix = Self.monthKey(year: year, month: month)
        return legs.filter { $0.dateKey.hasPrefix(prefix) }
            .sorted { $0.startAt < $1.startAt }
    }

    // MARK: 날짜별 차계부 행 계산/자동 등록

    /// 그날 업무용 포함 구간으로 차계부 행을 계산한다. 거래처가 없으면 행을 만들지 않는다.
    func proposeDayLog(dateKey: String) -> DayLog? {
        let dayLegs = effectiveLegs(legs.filter { $0.dateKey == dateKey })
            .filter { $0.purpose == .business && $0.included }
        guard let first = dayLegs.first else { return nil }
        // 집/회사로 돌아오는 거래처 구간도 거래처로 센다(거래처는 출발지).
        // 집/회사에서 집/회사로 가는 구간만 거래처가 될 수 없다.
        let clientLegs = dayLegs.filter {
            $0.isClientForLogbook && !($0.isHomeOrCompanyArrival && $0.isHomeOrCompanyDeparture)
        }
        guard let firstClient = clientLegs.first else { return nil }

        var clients: [String] = []
        for leg in clientLegs {
            let name = leg.clientPlaceName
            if !name.isEmpty, clients.last != name, clients.count < 3 {
                clients.append(name)
            }
        }
        guard !clients.isEmpty else { return nil }

        var clientKm = 0.0
        var destKm = 0.0
        var passedFirstClient = false
        for leg in dayLegs {
            if passedFirstClient {
                destKm += leg.distanceKm
            } else if leg.id == firstClient.id, leg.isHomeOrCompanyArrival {
                // 거래처에서 집/회사로 돌아오는 구간 자체는 도착지주행거리다.
                destKm += leg.distanceKm
                passedFirstClient = true
            } else {
                clientKm += leg.distanceKm
                if leg.id == firstClient.id { passedFirstClient = true }
            }
        }
        let last = dayLegs.last
        let returned = last.map { $0.isHomeOrCompanyArrival } ?? false
        return DayLog(
            dateKey: dateKey,
            departure: Self.normalizedPlaceName(first.fromName),
            clients: clients,
            clientKm: Int(clientKm.rounded()),
            destName: returned ? Self.normalizedPlaceName(last!.toName) : "",
            destKm: returned ? Int(destKm.rounded()) : nil)
    }

    /// 확신할 수 있는 업무일만 초안으로 자동 등록한다.
    /// 사용자가 저장한 행(수동 초안·확정)은 통째로 덮지 않되, 새 업무 구간이
    /// 확정·분류되면 비어 있는 최종도착지·도착지주행거리 등은 병합한다.
    /// 수동으로 넣은 출발지·거래처명은 보존한다.
    /// - 확정 행: 비어 있는 칸만 채운다.
    /// - 초안(수동 포함): 이름은 보존하고, 구간에서 계산되는 거리·최종도착지는
    ///   최신 구간 기준으로 갱신한다(구간이 더 붙으면 거리가 따라가야 하므로).
    /// 반환값은 실제로 바뀐 게 있는지 여부.
    @discardableResult
    func autoRegister(dateKey: String) -> Bool {
        guard let proposed = proposeDayLog(dateKey: dateKey) else {
            return mergeReturnHomeLeg(dateKey: dateKey)
        }
        if let index = dayLogs.firstIndex(where: { $0.dateKey == dateKey }) {
            let existing = dayLogs[index]
            guard existing.userEdited || existing.confirmed else {
                var updated = proposed
                updated.id = existing.id
                guard updated != existing else { return false }
                dayLogs[index] = updated
                dayLogs.sort { $0.dateKey < $1.dateKey }
                return true
            }
            var merged = existing
            if merged.departure.trimmingCharacters(in: .whitespaces).isEmpty {
                merged.departure = proposed.departure
            }
            if merged.clients.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                merged.clients = proposed.clients
            }
            // 거래처주행거리: 비어 있을 때만 채우되, 0(거래처에서 바로 복귀한
            // 구간만 있는 경우)은 실제 거리를 모르므로 채우지 않는다.
            // 초안이면 양수인 최신 계산값으로 갱신한다.
            if let proposedClientKm = proposed.clientKm, proposedClientKm > 0,
               merged.clientKm == nil || !merged.confirmed {
                merged.clientKm = proposedClientKm
            }
            if !proposed.destName.isEmpty,
               merged.destName.trimmingCharacters(in: .whitespaces).isEmpty || !merged.confirmed {
                merged.destName = proposed.destName
            }
            if let proposedDestKm = proposed.destKm,
               merged.destKm == nil || !merged.confirmed {
                merged.destKm = proposedDestKm
            }
            guard merged != existing else { return false }
            dayLogs[index] = merged
        } else {
            dayLogs.append(proposed)
        }
        dayLogs.sort { $0.dateKey < $1.dateKey }
        return true
    }

    /// proposeDayLog가 거래처 구간을 못 찾아 행을 못 만드는 경우의 마지막 병합.
    /// 이미 있는 외근 기록(수동 초안 등)에, 그날 업무용·포함 구간 중
    /// 집/회사로 돌아온 구간이 있으면 최종도착지·도착지주행거리를 채운다.
    /// 거래처 분류가 어긋나 있어도 수동 초안이 집 복귀를 반영하게 하기 위함이다.
    private func mergeReturnHomeLeg(dateKey: String) -> Bool {
        guard let index = dayLogs.firstIndex(where: { $0.dateKey == dateKey }) else {
            return false
        }
        let dayLegs = effectiveLegs(legs.filter { $0.dateKey == dateKey })
            .filter { $0.purpose == .business && $0.included }
        guard let returnLeg = dayLegs.last(where: {
            $0.isHomeOrCompanyArrival && !$0.isHomeOrCompanyDeparture
        }) else { return false }
        let existing = dayLogs[index]
        var merged = existing
        if merged.destName.trimmingCharacters(in: .whitespaces).isEmpty || !merged.confirmed {
            merged.destName = Self.normalizedPlaceName(returnLeg.toName)
        }
        if merged.destKm == nil || !merged.confirmed {
            merged.destKm = Int(returnLeg.distanceKm.rounded())
        }
        if merged.clients.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            merged.clients = [returnLeg.clientPlaceName]
        }
        guard merged != existing else { return false }
        dayLogs[index] = merged
        dayLogs.sort { $0.dateKey < $1.dateKey }
        return true
    }

    private var isReconciling = false

    /// 모든 날짜의 외근 기록을 구간 기준으로 다시 맞춘다.
    /// 구간 날짜뿐 아니라 외근 기록만 있는 날짜도 포함하고,
    /// 바뀐 게 있으면 저장과 백업 알림까지 여기서 끝낸다.
    /// (호출부가 저장을 빠뜨려 병합 결과가 사라지는 경로를 막는다.)
    @discardableResult
    func autoRegisterAll() -> Bool {
        guard !isReconciling else { return false }
        isReconciling = true
        defer { isReconciling = false }
        let dates = Set(legs.map(\.dateKey)).union(dayLogs.map(\.dateKey))
        var changed = false
        for dateKey in dates.sorted() {
            changed = autoRegister(dateKey: dateKey) || changed
        }
        if changed {
            save()
            statusText = "외근 기록을 주행 구간 기준으로 업데이트했어요"
            onMutate?(nil)
        }
        return changed
    }

    func dayLogs(year: Int, month: Int) -> [DayLog] {
        let prefix = Self.monthKey(year: year, month: month)
        return dayLogs.filter { $0.dateKey.hasPrefix(prefix) }
            .sorted { $0.dateKey < $1.dateKey }
    }

    func saveDayLog(_ dayLog: DayLog) {
        var edited = dayLog
        edited.userEdited = true
        if let index = dayLogs.firstIndex(where: { $0.id == edited.id }) {
            dayLogs[index] = edited
        } else if let index = dayLogs.firstIndex(where: { $0.dateKey == edited.dateKey }) {
            edited.id = dayLogs[index].id
            dayLogs[index] = edited
        } else {
            dayLogs.append(edited)
        }
        dayLogs.sort { $0.dateKey < $1.dateKey }
        save()
        onMutate?(edited.dateKey)
    }

    func deleteDayLog(id: UUID) {
        let dateKey = dayLogs.first(where: { $0.id == id })?.dateKey
        dayLogs.removeAll { $0.id == id }
        save()
        onMutate?(dateKey)
    }

    // MARK: 월별 CSV (공간 백업 형식 11열, 분류 포함)

    static let monthlyCSVHeader = "유형,차량,시작 일시,종료 일시,출발지,목적지,주행거리(km),업무/개인,업체명,포함여부,업체명여부"

    func monthlyCSV(year: Int, month: Int) -> String {
        var lines = [Self.monthlyCSVHeader]
        for leg in effectiveLegs(legs(year: year, month: month)) {
            let fields: [String] = [
                "주행",
                leg.vehicleName,
                Self.formatDateTime(leg.startAt),
                Self.formatDateTime(leg.endAt),
                leg.fromName,
                leg.toName,
                String(format: "%.3f", leg.distanceKm),
                leg.purpose.csvLabel,
                leg.isClient == true ? leg.clientPlaceName : "",
                leg.included ? "포함" : "제외",
                leg.isClient == nil ? "" : (leg.isClient == true ? "업체명" : "업체명아님"),
            ]
            lines.append(fields.map(Self.escapeCSV).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func monthlyCSVFileName(year: Int, month: Int) -> String {
        "\(Self.monthKey(year: year, month: month)).csv"
    }

    // MARK: 월별 차계부 엑셀 파일명

    /// 드라이브 차계부 폴더에 저장하는 월별 엑셀 파일명 (예: 차계부_2026-12.xlsx)
    func monthlyLogbookFileName(year: Int, month: Int) -> String {
        "차계부_\(Self.monthKey(year: year, month: month)).xlsx"
    }

    // MARK: 기존 CSV 보존 병합

    /// 드라이브에 이미 있는 CSV를 지우지 않고, 기존 헤더·행을 그대로 둔 채
    /// 중복을 뺀 새 행만 뒤에 추가한다.
    /// 헤더가 같지 않으면 기존 파일을 건드리지 않기 위해 headerMatches=false를 돌려준다.
    static func mergeCSV(existingText: String, newText: String,
                         keyColumns: [String]? = nil) -> (text: String, added: Int, headerMatches: Bool) {
        let existingRows = parseCSV(existingText)
        let newRows = parseCSV(newText)
        guard let existingHeader = existingRows.first, !existingHeader.isEmpty else {
            return (newText, max(0, newRows.count - 1), true)
        }
        guard let newHeader = newRows.first else {
            return (existingText, 0, false)
        }
        let normalizedExisting = existingHeader.map { $0.trimmingCharacters(in: .whitespaces) }
        let normalizedNew = newHeader.map { $0.trimmingCharacters(in: .whitespaces) }
        guard normalizedExisting == normalizedNew else {
            return (existingText, 0, false)
        }
        let keyIndexes: [Int]
        if let keyColumns, !keyColumns.isEmpty {
            keyIndexes = keyColumns.compactMap { name in
                normalizedExisting.firstIndex(of: name)
            }
        } else {
            keyIndexes = []
        }
        func rowKey(_ row: [String]) -> String {
            if keyIndexes.isEmpty {
                return row.joined(separator: "\u{1F}")
            }
            return keyIndexes.map { index in
                (index < row.count ? row[index] : "").trimmingCharacters(in: .whitespaces)
            }.joined(separator: "\u{1F}")
        }
        // 같은 키(시작 일시)의 기존 행은 새 내용으로 갱신한다. 분류 수정이
        // 백업 파일에 반영되지 않던 문제 방지. 새 행은 뒤에 붙이고,
        // 새 CSV에 없는 기존 행은 그대로 보존한다.
        var rows = Array(existingRows.dropFirst())
        var indexByKey: [String: Int] = [:]
        for (index, row) in rows.enumerated() { indexByKey[rowKey(row)] = index }
        var changed = 0
        for row in newRows.dropFirst() {
            if row.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) { continue }
            let key = rowKey(row)
            if let index = indexByKey[key] {
                if rows[index] != row {
                    rows[index] = row
                    changed += 1
                }
            } else {
                indexByKey[key] = rows.count
                rows.append(row)
                changed += 1
            }
        }
        guard changed > 0 else {
            return (existingText, 0, true)
        }
        let lineEnding = existingText.contains("\r\n") ? "\r\n" : "\n"
        let allRows = [existingHeader] + rows
        let text = allRows.map { $0.map(escapeCSV).joined(separator: ",") }
            .joined(separator: lineEnding) + lineEnding
        return (text, changed, true)
    }

    /// 기존 공간 CSV(11열)나 TesDrive 형식 CSV(17열)를 가져와 이어 쓴다.
    /// 이미 있는 구간(같은 날짜, 시작 2분 이내, 거리 0.2km 이내)은 건너뛴다.
    @discardableResult
    func importCSV(data: Data) throws -> Int {
        guard let text = String(data: data, encoding: .utf8) else {
            throw NSError(domain: "LogbookImport", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "CSV를 읽지 못했어요"])
        }
        let rows = Self.parseCSV(text)
        guard let header = rows.first else { return 0 }
        func column(_ name: String) -> Int? { header.firstIndex(of: name) }
        guard let startCol = column("시작 일시"), let endCol = column("종료 일시"),
              let fromCol = column("출발지"), let toCol = column("목적지"),
              let distanceCol = column("주행거리(km)") else {
            throw NSError(domain: "LogbookImport", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "차계부 CSV 형식이 아니에요"])
        }
        let vehicleCol = column("차량")
        let purposeCol = column("업무/개인")
        let clientCol = column("업체명")
        let includedCol = column("포함여부")
        let clientFlagCol = column("업체명여부")

        var added = 0
        for row in rows.dropFirst() {
            guard row.count > max(startCol, endCol, fromCol, toCol, distanceCol),
                  let startAt = Self.parseDateTime(row[startCol]),
                  let endAt = Self.parseDateTime(row[endCol]),
                  let distance = Double(row[distanceCol]) else { continue }
            let duplicate = legs.contains { leg in
                leg.dateKey == Self.dateKey(for: startAt)
                    && abs(leg.startAt.timeIntervalSince(startAt)) <= 120
                    && abs(leg.distanceKm - distance) <= 0.2
            }
            if duplicate { continue }
            var purpose: LegPurpose = .personal
            var purposeKnown = false
            if let purposeCol, row.count > purposeCol {
                switch row[purposeCol] {
                case "업무": purpose = .business; purposeKnown = true
                case "개인": purpose = .personal; purposeKnown = true
                default: break
                }
            }
            var isClient: Bool?
            if let clientFlagCol, row.count > clientFlagCol {
                if row[clientFlagCol] == "업체명" { isClient = true }
                else if row[clientFlagCol] == "업체명아님" { isClient = false }
            }
            let clientName = (clientCol != nil && row.count > clientCol!) ? row[clientCol!] : ""
            if isClient == nil, !clientName.isEmpty { isClient = true }
            let included = (includedCol != nil && row.count > includedCol!)
                ? row[includedCol!] != "제외" : purpose == .business
            let fromCoord = Self.parseCoordinate(row[fromCol])
            let toCoord = Self.parseCoordinate(row[toCol])
            let toName = Self.normalizedPlaceName(row[toCol])
            // 집/회사 도착이어도 거래처 구간일 수 있다(거래처는 출발지).
            var importedClientName = clientName
            if isClient == true,
               ["집", "사무실", ""].contains(Self.normalizedPlaceName(importedClientName)) {
                importedClientName = Self.normalizedPlaceName(row[fromCol])
            }
            legs.append(LogbookLeg(
                vehicleName: (vehicleCol != nil && row.count > vehicleCol!) ? row[vehicleCol!] : "모델Y",
                startAt: startAt, endAt: endAt,
                fromName: Self.normalizedPlaceName(row[fromCol]),
                toName: toName,
                fromLatitude: fromCoord?.lat, fromLongitude: fromCoord?.lon,
                toLatitude: toCoord?.lat, toLongitude: toCoord?.lon,
                distanceKm: distance, purpose: purpose, isClient: isClient,
                clientName: importedClientName, included: included,
                userEdited: purposeKnown, source: "import"))
            added += 1
        }
        legs.sort { $0.startAt < $1.startAt }
        autoRegisterAll()
        save()
        return added
    }

    static func parseCoordinate(_ text: String) -> (lat: Double, lon: Double)? {
        let parts = text.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]),
              (33...39).contains(lat), (124...132).contains(lon) else { return nil }
        return (lat, lon)
    }

    static func formatDateTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter.string(from: date)
    }

    static func parseDateTime(_ text: String) -> Date? {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        if let date = formatter.date(from: text.trimmingCharacters(in: .whitespaces)) {
            return date
        }
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.date(from: text.trimmingCharacters(in: .whitespaces))
    }

    static func escapeCSV(_ field: String) -> String {
        if field.contains(",") || field.contains("\"") || field.contains("\n") {
            return "\"" + field.replacingOccurrences(of: "\"", with: "\"\"") + "\""
        }
        return field
    }

    static func parseCSV(_ text: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        var chars = Array(text.replacingOccurrences(of: "\u{FEFF}", with: ""))
        chars.append("\n")
        var i = 0
        while i < chars.count {
            let char = chars[i]
            if inQuotes {
                if char == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 1
                    } else {
                        inQuotes = false
                    }
                } else {
                    field.append(char)
                }
            } else if char == "\"" {
                inQuotes = true
            } else if char == "," {
                row.append(field)
                field = ""
            } else if char == "\n" || char == "\r" {
                if char == "\r", i + 1 < chars.count, chars[i + 1] == "\n" { i += 1 }
                row.append(field)
                field = ""
                if row.count > 1 || !(row.first ?? "").isEmpty {
                    rows.append(row)
                }
                row = []
            } else {
                field.append(char)
            }
            i += 1
        }
        return rows
    }
}

// MARK: - 주행기록·차계부 탭 (시안 2: 월 요약 · 날짜별 구간 · 내보내기)

struct LogbookView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.openURL) private var openURL
    @State private var coordinateAddresses: [String: String] = [:]
    private var store: LogbookStore { model.logbook }
    private var drive: GoogleDriveSync { model.driveSync }
    @State private var year: Int
    @State private var month: Int
    @State private var showLogbookPreview = false
    @State private var mergeSelection: Set<UUID> = []
    @State private var expandedLegs: Set<UUID> = []
    @State private var editingDayLog: DayLog?
    @State private var showDriveGuide = false
    @State private var driveClientId = ""
    /// 주행기록·차계부 섹션 접기/펴기. 화면에 들어오면 둘 다 접힌 상태로 시작한다.
    @State private var tripsExpanded = false
    @State private var logbookExpanded = false

    private struct LegDay: Identifiable {
        var id: String { dateKey }
        let dateKey: String
        let legs: [LogbookLeg]
    }

    init() {
        let now = Date()
        let calendar = Calendar(identifier: .gregorian)
        _year = State(initialValue: calendar.component(.year, from: now))
        _month = State(initialValue: calendar.component(.month, from: now))
    }

    private var monthLegs: [LogbookLeg] { store.legs(year: year, month: month) }
    private var monthDayLogs: [DayLog] { store.dayLogs(year: year, month: month) }
    /// 합쳐진 구간을 하나로 접은 목록. 요약 숫자는 이 기준으로 센다.
    private var effectiveLegs: [LogbookLeg] { store.effectiveLegs(monthLegs) }
    private var businessLegs: [LogbookLeg] {
        effectiveLegs.filter { $0.purpose == .business && $0.included }
    }
    private var businessKm: Double {
        businessLegs.reduce(0) { $0 + $1.distanceKm }
    }
    private var driveDays: Int {
        Set(effectiveLegs.map { $0.dateKey }).count
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    header
                    monthBar
                    recordSection
                    logbookSection
                    statusMessage
                    driveSyncCard
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .safeAreaInset(edge: .bottom) { mergeBar }
            .sheet(item: $editingDayLog) { dayLog in
                DayLogEditView(dayLog: dayLog) { edited in
                    store.saveDayLog(edited)
                }
            }
            .sheet(isPresented: $showLogbookPreview) {
                LogbookPreviewView(year: year, month: month, dayLogs: monthDayLogs)
            }
            .onAppear {
                driveClientId = drive.clientId
                refresh()
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func refresh() {
        let added = store.sync(appLegs: model.legs, sends: model.sendRecords,
                               home: model.homePlace, company: model.companyPlace)
        store.autoRegisterAll()
        if added > 0 {
            store.statusText = "새 구간 \(added)개를 가져왔어요"
        }
    }

    // MARK: 머리말 · 월 이동

    private var header: some View {
        DriveScreenHeader(title: "주행기록", subtitle: "모든 구간은 주행기록, 업무용만 차계부로 정리해요")
    }

    private var monthBar: some View {
        HStack(spacing: 10) {
            Text("\(String(year))년 \(String(month))월")
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
            Spacer(minLength: 8)
            monthSwitcher
        }
    }

    private var monthSwitcher: some View {
        HStack(spacing: 18) {
            Button { moveMonth(-1) } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button { moveMonth(1) } label: {
                Image(systemName: "chevron.right")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .frame(width: 32, height: 32)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func moveMonth(_ delta: Int) {
        var newMonth = month + delta
        var newYear = year
        if newMonth < 1 { newMonth = 12; newYear -= 1 }
        if newMonth > 12 { newMonth = 1; newYear += 1 }
        month = newMonth
        year = newYear
        mergeSelection = []
        expandedLegs = []
    }

    // MARK: 주행기록 (원본 구간) / 차계부 (업무용 정리)

    private var totalKm: Double {
        effectiveLegs.reduce(0) { $0 + $1.distanceKm }
    }

    private var recordSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            collapsibleSectionHeader(
                "주행기록",
                subtitle: "업무·개인 구분 없이 기록한 모든 구간",
                summary: "\(monthLegs.count)건 · \(String(format: "%.1f km", totalKm)) · \(driveDays)일",
                isExpanded: tripsExpanded
            ) {
                withAnimation(.easeInOut(duration: 0.2)) { tripsExpanded.toggle() }
            }
            if tripsExpanded {
                HStack(spacing: 8) {
                    DriveStatTile(value: "\(monthLegs.count)건", label: "전체 구간")
                    DriveStatTile(value: String(format: "%.1f km", totalKm), label: "총 주행거리")
                    DriveStatTile(value: "\(driveDays)일", label: "운행 일수")
                }
                legList
            }
        }
    }

    private var logbookSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            collapsibleSectionHeader(
                "차계부 · 외근 기록",
                subtitle: "업무용 구간만 거래처·거리로 정리",
                summary: "업무 \(businessLegs.count)건 · \(String(format: "%.1f km", businessKm)) · 외근 \(monthDayLogs.count)일",
                isExpanded: logbookExpanded
            ) {
                withAnimation(.easeInOut(duration: 0.2)) { logbookExpanded.toggle() }
            }
            if logbookExpanded {
                HStack(spacing: 8) {
                    DriveStatTile(value: String(format: "%.1f km", businessKm), label: "업무 거리")
                    DriveStatTile(value: "\(businessLegs.count)건", label: "업무 구간")
                    DriveStatTile(value: "\(monthDayLogs.count)일", label: "외근 기록")
                }
                dayLogCard
                excelCard
            }
        }
    }

    /// 접고 펼 수 있는 섹션 머리말. 접혀 있을 때는 건수·요약을 보여 주고, 탭하면 펼쳐진다.
    private func collapsibleSectionHeader(_ title: String, subtitle: String,
                                          summary: String, isExpanded: Bool,
                                          onToggle: @escaping () -> Void) -> some View {
        Button(action: onToggle) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title)
                        .font(.system(size: 18, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Text(isExpanded ? subtitle : summary)
                        .font(.system(size: isExpanded ? 12 : 13,
                                      weight: isExpanded ? .regular : .semibold))
                        .foregroundStyle(isExpanded ? DriveTheme.textSecondary : DriveTheme.blue)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.textTertiary)
                    .rotationEffect(.degrees(isExpanded ? 180 : 0))
                    .frame(width: 32, height: 32)
                    .background(DriveTheme.card)
                    .clipShape(Circle())
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    // MARK: 날짜별 주행 구간

    private var dayGroups: [LegDay] {
        let sorted = monthLegs.sorted { $0.startAt > $1.startAt }
        var keys: [String] = []
        var map: [String: [LogbookLeg]] = [:]
        for leg in sorted {
            if map[leg.dateKey] == nil {
                keys.append(leg.dateKey)
                map[leg.dateKey] = []
            }
            map[leg.dateKey]?.append(leg)
        }
        return keys.map { LegDay(dateKey: $0, legs: map[$0] ?? []) }
    }

    @ViewBuilder
    private var legList: some View {
        if monthLegs.isEmpty {
            DriveCard(spacing: 6) {
                Text("이 달 주행기록이 없어요")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Text("주행 탭에서 기록을 시작하면 기어 P → D/R 구간이 자동으로 주행기록에 쌓여요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        } else {
            // 이 달 주행구간 목록은 약 5개 항목 높이만 보이고, 나머지는 이 영역 안에서 스크롤한다.
            ScrollView(.vertical, showsIndicators: true) {
                VStack(alignment: .leading, spacing: 16) {
                    ForEach(dayGroups) { group in
                        VStack(alignment: .leading, spacing: 8) {
                            Text(dayTitle(group.dateKey))
                                .font(.system(size: 14, weight: .bold))
                                .foregroundStyle(DriveTheme.textPrimary)
                            ForEach(group.legs) { leg in
                                legCard(leg)
                            }
                        }
                    }
                }
                .padding(.trailing, 2)
                .padding(.bottom, 4)
            }
            .frame(height: 360)
        }
    }

    private func dayTitle(_ dateKey: String) -> String {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.timeZone = TimeZone(identifier: "Asia/Seoul")
        parser.dateFormat = "yyyy-MM-dd"
        guard let date = parser.date(from: dateKey) else { return dateKey }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "M월 d일 (E)"
        return formatter.string(from: date)
    }

    private func legCard(_ leg: LogbookLeg) -> some View {
        let expanded = expandedLegs.contains(leg.id)
        let mergeSelected = mergeSelection.contains(leg.id)
        let dimmed = leg.purpose == .personal
        return VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .center, spacing: 8) {
                    DriveBadge(text: leg.purpose.label,
                               background: badgeColor(leg),
                               foreground: dimmed ? DriveTheme.textSecondary : Color.white)
                    Text("\(leg.fromName) → \(leg.toName)")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(dimmed ? Color.white.opacity(0.72) : DriveTheme.textPrimary)
                        .lineLimit(expanded ? 3 : 1)
                    Spacer(minLength: 6)
                    Text(String(format: "%.1f km", leg.distanceKm))
                        .font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(dimmed ? Color.white.opacity(0.72) : DriveTheme.textPrimary)
                        .lineLimit(1)
                }
                Text(legDetail(leg))
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(2)
            }
            .contentShape(Rectangle())
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if expanded {
                        expandedLegs.remove(leg.id)
                    } else {
                        expandedLegs.insert(leg.id)
                    }
                }
            }
            if needsCoordinateHelp(leg) {
                coordinateHelp(leg)
            }
            if expanded {
                legControls(leg)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DriveTheme.card)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(mergeSelected ? DriveTheme.blue : Color.clear, lineWidth: 1.5)
        )
    }

    private func badgeColor(_ leg: LogbookLeg) -> Color {
        switch leg.purpose {
        case .business: return DriveTheme.greenDeep
        case .personal: return DriveTheme.cardRaised
        }
    }

    private func legDetail(_ leg: LogbookLeg) -> String {
        var parts = ["\(clockText(leg.startAt)) 출발", "\(clockText(leg.endAt)) 도착"]
        switch leg.purpose {
        case .business:
            if leg.isClientForLogbook {
                let name = leg.clientPlaceName
                parts.append(name.isEmpty ? "거래처" : "거래처 \(name)")
            } else if leg.isHomeOrCompanyArrival {
                parts.append("거리만 포함")
            } else {
                parts.append("단순 경유")
            }
            parts.append(leg.included ? "차계부 반영" : "차계부 제외")
        case .personal:
            parts.append("차계부 제외")
        }
        if leg.mergedGroupId != nil { parts.append("합쳐진 구간") }
        return parts.joined(separator: " · ")
    }

    private func clockText(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "ko_KR")
        formatter.timeZone = TimeZone(identifier: "Asia/Seoul")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: date)
    }


    // MARK: 좌표 구간 추정 · 카카오맵 경로
    // 공간 방식: 출발/도착 중 한곳이라도 좌표만 있으면 1km 안의 전송 기록·기존 구간·집/회사에서
    // 추정 장소를 보여주고(자동 확정은 안 함, 탭하면 채움), 카카오맵 경로 보기를 제공한다.

    private struct CoordinateEndpoint {
        let isDeparture: Bool
        let name: String
        let latitude: Double?
        let longitude: Double?
        var label: String { isDeparture ? "출발지" : "도착지" }
    }

    private func isCoordinateOnlyName(_ name: String) -> Bool {
        name.trimmingCharacters(in: .whitespaces) == "위치 미상"
            || LogbookStore.parseCoordinate(name) != nil
    }

    private func endpointCoordinate(name: String, latitude: Double?,
                                    longitude: Double?) -> (lat: Double, lon: Double)? {
        if let latitude, let longitude { return (latitude, longitude) }
        return LogbookStore.parseCoordinate(name)
    }

    private func coordinateEndpoints(_ leg: LogbookLeg) -> [CoordinateEndpoint] {
        var endpoints: [CoordinateEndpoint] = []
        if isCoordinateOnlyName(leg.fromName) {
            let coord = endpointCoordinate(name: leg.fromName,
                                           latitude: leg.fromLatitude, longitude: leg.fromLongitude)
            endpoints.append(CoordinateEndpoint(isDeparture: true, name: leg.fromName,
                                                latitude: coord?.lat, longitude: coord?.lon))
        }
        if isCoordinateOnlyName(leg.toName) {
            let coord = endpointCoordinate(name: leg.toName,
                                           latitude: leg.toLatitude, longitude: leg.toLongitude)
            endpoints.append(CoordinateEndpoint(isDeparture: false, name: leg.toName,
                                                latitude: coord?.lat, longitude: coord?.lon))
        }
        return endpoints
    }

    private func needsCoordinateHelp(_ leg: LogbookLeg) -> Bool {
        !coordinateEndpoints(leg).isEmpty
    }

    /// 1km 안의 알려진 장소 후보. 전송 기록, 기존 구간의 이름, 집/회사에서 모은다.
    private func estimateCandidates(_ endpoint: CoordinateEndpoint) -> [(name: String, meters: Double)] {
        guard let lat = endpoint.latitude, let lon = endpoint.longitude else { return [] }
        var best: [String: Double] = [:]
        func add(name rawName: String, latitude: Double?, longitude: Double?) {
            guard let latitude, let longitude else { return }
            let name = LogbookStore.normalizedPlaceName(rawName)
            guard !name.isEmpty, !isCoordinateOnlyName(name) else { return }
            let meters = LogbookStore.distanceMeters(lat1: lat, lon1: lon,
                                                     lat2: latitude, lon2: longitude)
            guard meters <= 1000 else { return }
            if best[name] == nil || meters < best[name]! { best[name] = meters }
        }
        for send in model.sendRecords {
            add(name: send.placeName, latitude: send.latitude, longitude: send.longitude)
        }
        if let home = model.homePlace {
            add(name: "집", latitude: home.latitude, longitude: home.longitude)
        }
        if let company = model.companyPlace {
            add(name: "사무실", latitude: company.latitude, longitude: company.longitude)
        }
        for other in store.legs {
            add(name: other.fromName, latitude: other.fromLatitude, longitude: other.fromLongitude)
            add(name: other.toName, latitude: other.toLatitude, longitude: other.toLongitude)
            if !other.clientName.isEmpty {
                add(name: other.clientName, latitude: other.toLatitude, longitude: other.toLongitude)
            }
        }
        return best.map { (name: $0.key, meters: $0.value) }
            .sorted { $0.meters < $1.meters }
            .prefix(3)
            .map { $0 }
    }

    private func fillEstimate(_ leg: LogbookLeg, endpoint: CoordinateEndpoint, name: String) {
        var edited = leg
        if endpoint.isDeparture {
            edited.fromName = name
        } else {
            edited.toName = name
            if edited.isClient == true,
               edited.clientName.isEmpty || isCoordinateOnlyName(edited.clientName) {
                edited.clientName = name
            }
        }
        store.updateLeg(edited)
    }

    private func addressKey(_ leg: LogbookLeg, _ endpoint: CoordinateEndpoint) -> String {
        "\(leg.id.uuidString)-\(endpoint.isDeparture ? "from" : "to")"
    }

    private func loadCoordinateAddresses(_ leg: LogbookLeg) async {
        guard !model.kakaoKey.isEmpty else { return }
        for endpoint in coordinateEndpoints(leg) {
            let key = addressKey(leg, endpoint)
            guard coordinateAddresses[key] == nil,
                  let lat = endpoint.latitude, let lon = endpoint.longitude else { continue }
            if let address = try? await KakaoPlaceSearch.reverseAddress(
                latitude: lat, longitude: lon, apiKey: model.kakaoKey) {
                coordinateAddresses[key] = address
            }
        }
    }

    @ViewBuilder
    private func coordinateHelp(_ leg: LogbookLeg) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(coordinateEndpoints(leg), id: \.isDeparture) { endpoint in
                let candidates = estimateCandidates(endpoint)
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(endpoint.label) 좌표로 기록됨")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.textSecondary)
                    if candidates.isEmpty {
                        Text("1km 안에 추정할 만한 장소가 없어요")
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textTertiary)
                    } else {
                        ForEach(candidates, id: \.name) { candidate in
                            Button {
                                fillEstimate(leg, endpoint: endpoint, name: candidate.name)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "mappin.and.ellipse")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("\(candidate.name) 근처로 추정 · \(Int(candidate.meters.rounded()))m")
                                        .font(.system(size: 13, weight: .semibold))
                                        .lineLimit(1)
                                    Spacer(minLength: 6)
                                    Text("채우기")
                                        .font(.system(size: 12, weight: .bold))
                                }
                                .foregroundStyle(DriveTheme.blue)
                                .padding(.horizontal, 10)
                                .frame(height: 36)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(DriveTheme.card)
                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    if let address = coordinateAddresses[addressKey(leg, endpoint)] {
                        Text("주소: \(address)")
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .lineLimit(2)
                    }
                }
            }
            Button {
                openKakaoRoute(leg)
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "map")
                        .font(.system(size: 13, weight: .bold))
                    Text("카카오맵에서 경로 보기")
                        .font(.system(size: 13, weight: .bold))
                }
                .foregroundStyle(Color.white)
                .frame(maxWidth: .infinity)
                .frame(height: 40)
                .background(DriveTheme.blue)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.plain)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DriveTheme.cardRaised)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .task(id: leg.id) { await loadCoordinateAddresses(leg) }
    }

    /// 이름만 있는 쪽은 카카오 검색으로 좌표를 찾아 양쪽 다 좌표로 경로를 연다.
    private func resolvedCoordinate(name: String, latitude: Double?, longitude: Double?,
                                    near: (lat: Double, lon: Double)?) async -> (lat: Double, lon: Double)? {
        if let coord = endpointCoordinate(name: name, latitude: latitude, longitude: longitude) {
            return coord
        }
        let normalized = LogbookStore.normalizedPlaceName(name)
        if normalized == "집", let home = model.homePlace {
            return (home.latitude, home.longitude)
        }
        if normalized == "사무실", let company = model.companyPlace {
            return (company.latitude, company.longitude)
        }
        guard !model.kakaoKey.isEmpty,
              let places = try? await KakaoPlaceSearch.search(
                keyword: normalized, apiKey: model.kakaoKey, near: near),
              !places.isEmpty else { return nil }
        if let near {
            let closest = places.min { a, b in
                LogbookStore.distanceMeters(lat1: near.lat, lon1: near.lon,
                                            lat2: a.latitude, lon2: a.longitude)
                    < LogbookStore.distanceMeters(lat1: near.lat, lon1: near.lon,
                                                  lat2: b.latitude, lon2: b.longitude)
            }
            if let closest { return (closest.latitude, closest.longitude) }
        }
        return (places[0].latitude, places[0].longitude)
    }

    private func openKakaoRoute(_ leg: LogbookLeg) {
        Task {
            let fromKnown = endpointCoordinate(name: leg.fromName,
                                               latitude: leg.fromLatitude, longitude: leg.fromLongitude)
            let toKnown = endpointCoordinate(name: leg.toName,
                                             latitude: leg.toLatitude, longitude: leg.toLongitude)
            guard let from = await resolvedCoordinate(name: leg.fromName,
                                                      latitude: leg.fromLatitude,
                                                      longitude: leg.fromLongitude,
                                                      near: toKnown),
                  let to = await resolvedCoordinate(name: leg.toName,
                                                    latitude: leg.toLatitude,
                                                    longitude: leg.toLongitude,
                                                    near: fromKnown) else {
                store.statusText = "경로 좌표를 찾지 못했어요. 카카오 키를 확인하세요"
                return
            }
            let fromText = String(format: "%.6f,%.6f", from.lat, from.lon)
            let toText = String(format: "%.6f,%.6f", to.lat, to.lon)
            if let appURL = URL(string: "kakaomap://route?sp=\(fromText)&ep=\(toText)&by=CAR") {
                openURL(appURL) { accepted in
                    if !accepted {
                        let fromName = isCoordinateOnlyName(leg.fromName) ? "출발지" : leg.fromName
                        let toName = isCoordinateOnlyName(leg.toName) ? "목적지" : leg.toName
                        let encodedFrom = fromName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? fromName
                        let encodedTo = toName.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? toName
                        if let webURL = URL(string: "https://map.kakao.com/link/from/\(encodedFrom),\(fromText)/to/\(encodedTo),\(toText)") {
                            openURL(webURL)
                        }
                    }
                }
            }
        }
    }

    // MARK: 구간 수정

    @ViewBuilder
    private func legControls(_ leg: LogbookLeg) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            // 업무용 토글 하나만 둔다. 기본은 개인용이고 켜면 차계부에 포함된다.
            DriveToggleRow(title: "업무용",
                           subtitle: leg.purpose == .business
                               ? "차계부에 포함"
                               : "끄면 개인용 · 차계부 제외",
                           isOn: businessBinding(leg))
            if leg.purpose == .business {
                DriveSegmented(options: [(true, "거래처"), (false, "단순 경유")],
                               tint: DriveTheme.green,
                               selection: clientBinding(leg))
                if leg.isClient == true {
                    TextField("거래처명", text: clientNameBinding(leg))
                        .autocorrectionDisabled()
                        .driveField()
                }
            }
            TextField("출발지", text: fromNameBinding(leg))
                .autocorrectionDisabled()
                .driveField()
            DriveToggleRow(title: "차계부 포함",
                           subtitle: "포함해야 엑셀·CSV에 들어가요",
                           isOn: includedBinding(leg))
            HStack(spacing: 8) {
                Button {
                    toggleMerge(leg)
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: mergeSelection.contains(leg.id)
                              ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 12, weight: .bold))
                        Text(mergeSelection.contains(leg.id) ? "합치기 선택됨" : "합치기 선택")
                            .font(.system(size: 12, weight: .semibold))
                    }
                    .foregroundStyle(mergeSelection.contains(leg.id)
                                     ? DriveTheme.blue : DriveTheme.textSecondary)
                }
                .buttonStyle(.plain)
                Spacer(minLength: 8)
                if leg.mergedGroupId != nil {
                    Button {
                        store.unmergeLeg(id: leg.id)
                        store.autoRegisterAll()
                    } label: {
                        Text("합치기 취소")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.textSecondary)
                    }
                    .buttonStyle(.plain)
                }
                Button {
                    store.deleteLeg(id: leg.id)
                    mergeSelection.remove(leg.id)
                } label: {
                    Text("구간 삭제")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.red)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.top, 2)
    }

    private func toggleMerge(_ leg: LogbookLeg) {
        withAnimation(.easeInOut(duration: 0.15)) {
            if mergeSelection.contains(leg.id) {
                mergeSelection.remove(leg.id)
            } else {
                mergeSelection.insert(leg.id)
            }
        }
    }

    @ViewBuilder
    private var mergeBar: some View {
        if mergeSelection.count >= 2 {
            HStack(spacing: 12) {
                Text("구간 \(mergeSelection.count)개 선택")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Button("선택 해제") {
                    withAnimation { mergeSelection = [] }
                }
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DriveTheme.textSecondary)
                .buttonStyle(.plain)
                Button {
                    store.mergeLegs(ids: mergeSelection)
                    mergeSelection = []
                    store.autoRegisterAll()
                } label: {
                    Text("합치기")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 16)
                        .frame(height: 36)
                        .background(DriveTheme.blue)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(DriveTheme.cardRaised)
            .overlay(alignment: .top) {
                Rectangle().fill(DriveTheme.stroke).frame(height: 1)
            }
        }
    }

    private func businessBinding(_ leg: LogbookLeg) -> Binding<Bool> {
        Binding(get: { leg.purpose == .business }, set: { newValue in
            var edited = leg
            edited.purpose = newValue ? .business : .personal
            // 업무용으로 바꾸면 화면에 '거래처'로 표시되는 기본값을 실제 저장값으로도 확정한다.
            if newValue, edited.isClient == nil {
                edited.isClient = true
                edited.clientName = edited.clientPlaceName
            }
            store.updateLeg(edited)
        })
    }

    private func clientBinding(_ leg: LogbookLeg) -> Binding<Bool> {
        Binding(get: { leg.isClient ?? true }, set: { newValue in
            var edited = leg
            edited.isClient = newValue
            if newValue {
                edited.clientName = edited.clientPlaceName
            }
            store.updateLeg(edited)
        })
    }

    private func clientNameBinding(_ leg: LogbookLeg) -> Binding<String> {
        Binding(get: { leg.clientName }, set: { newValue in
            var edited = leg
            edited.clientName = newValue
            store.updateLeg(edited)
        })
    }

    private func fromNameBinding(_ leg: LogbookLeg) -> Binding<String> {
        Binding(get: { leg.fromName }, set: { newValue in
            var edited = leg
            edited.fromName = newValue
            store.updateLeg(edited)
        })
    }

    private func includedBinding(_ leg: LogbookLeg) -> Binding<Bool> {
        Binding(get: { leg.included }, set: { newValue in
            var edited = leg
            edited.included = newValue
            store.updateLeg(edited)
        })
    }

    // MARK: 차계부 행 (엑셀용)

    private var dayLogCard: some View {
        DriveCard(spacing: 10) {
            VStack(alignment: .leading, spacing: 3) {
                Text("외근 기록")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Text("엑셀에 들어가는 업무용 날짜별 정리 · \(monthDayLogs.count)일")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if monthDayLogs.isEmpty {
                Text("아직 외근 기록이 없어요. 업무용 구간에 거래처를 지정하면 자동으로 만들어져요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
            ForEach(monthDayLogs) { dayLog in
                VStack(alignment: .leading, spacing: 10) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dayLogTitle(dayLog))
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(DriveTheme.textPrimary)
                        Text(dayLog.routeText)
                            .font(.system(size: 14))
                            .foregroundStyle(DriveTheme.textPrimary)
                            .lineLimit(2)
                        Text(dayLogDetail(dayLog))
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textSecondary)
                    }
                    HStack(spacing: 8) {
                        dayLogActionButton("수정", color: DriveTheme.blue) {
                            editingDayLog = dayLog
                        }
                        dayLogActionButton(dayLog.confirmed ? "확정됨" : "확정",
                                           color: dayLog.confirmed ? DriveTheme.green : DriveTheme.textPrimary) {
                            var edited = dayLog
                            edited.confirmed.toggle()
                            store.saveDayLog(edited)
                        }
                        dayLogActionButton("삭제", color: DriveTheme.red) {
                            store.deleteDayLog(id: dayLog.id)
                        }
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DriveTheme.cardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .stroke(DriveTheme.stroke, lineWidth: 1)
                )
            }
            DriveTextButton(title: "외근 기록 직접 추가") {
                editingDayLog = DayLog(dateKey: LogbookStore.dateKey(for: Date()),
                                       departure: "집", clients: [""],
                                       clientKm: nil, destName: "", destKm: nil)
            }
        }
    }

    private func dayLogActionButton(_ title: String, color: Color,
                                    action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 15, weight: .bold))
                .foregroundStyle(color)
                .frame(maxWidth: .infinity)
                .frame(height: 46)
                .background(DriveTheme.field)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func dayLogTitle(_ dayLog: DayLog) -> String {
        let parts = dayLog.dateKey.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]) else {
            return dayLog.dateKey
        }
        return "\(month)/\(day)"
    }

    private func dayLogDetail(_ dayLog: DayLog) -> String {
        var parts: [String] = []
        if let clientKm = dayLog.clientKm { parts.append("거래처까지 \(clientKm)km") }
        if let destKm = dayLog.destKm { parts.append("이후 \(destKm)km") }
        if let total = dayLog.totalKm { parts.append("합계 \(total)km") }
        parts.append(dayLog.confirmed ? "확정" : "초안")
        return parts.joined(separator: " · ")
    }

    // MARK: 구글 드라이브 연결 (화면 최하단)

    private var driveSyncCard: some View {
        DriveCard(spacing: 8) {
            driveBlock
        }
    }

    // MARK: 차계부 엑셀

    private var excelCard: some View {
        DriveCard(spacing: 8) {
            Text("차계부 엑셀")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
            DrivePrimaryButton(title: "차계부 파일 미리보기", tint: DriveTheme.blue) {
                showLogbookPreview = true
            }
        }
    }

    @ViewBuilder
    private var driveBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Text("구글 드라이브 · 드라이브로그/주행기록·차계부")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                Spacer(minLength: 8)
                Text(drive.isConnected ? "연결됨" : "연결 안 됨")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(drive.isConnected ? DriveTheme.green : DriveTheme.textSecondary)
            }
            if drive.isConnected {
                Text("자동 백업 중이에요. 앱 시작·구간 확정·분류 수정 때마다 주행기록 CSV와 차계부 엑셀이 드라이브에 업데이트돼요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            } else {
                TextField("구글 OAuth 클라이언트 ID", text: $driveClientId)
                    .autocorrectionDisabled()
                    .textInputAutocapitalization(.never)
                    .driveField()
                if driveClientId.trimmingCharacters(in: .whitespaces) == GoogleDriveSync.defaultClientId {
                    Text("발급받은 클라이언트 ID가 채워져 있어요. 그대로 '구글 드라이브 연결'을 누르면 됩니다.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                DrivePrimaryButton(title: "구글 드라이브 연결",
                                   tint: DriveTheme.blue,
                                   enabled: !driveClientId.trimmingCharacters(in: .whitespaces).isEmpty) {
                    drive.clientId = driveClientId.trimmingCharacters(in: .whitespaces)
                    Task { await model.connectGoogleDrive() }
                }
                DriveTextButton(title: showDriveGuide ? "설정 안내 접기" : "설정 안내 보기") {
                    showDriveGuide.toggle()
                }
                if showDriveGuide {
                    Text(GoogleDriveSync.setupGuide)
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textTertiary)
                }
                Text("연결하면 자동 백업이 시작돼요.")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
            if !drive.statusText.isEmpty {
                Text(drive.statusText)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
            }
        }
    }

    @ViewBuilder
    private var statusMessage: some View {
        if !store.statusText.isEmpty {
            Text(store.statusText)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textTertiary)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }


}

// MARK: - 차계부 행 수정

private struct DayLogEditView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var draft: DayLog
    @State private var clientKmText: String
    @State private var destKmText: String
    let onSave: (DayLog) -> Void

    init(dayLog: DayLog, onSave: @escaping (DayLog) -> Void) {
        _draft = State(initialValue: dayLog)
        _clientKmText = State(initialValue: dayLog.clientKm.map(String.init) ?? "")
        _destKmText = State(initialValue: dayLog.destKm.map(String.init) ?? "")
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("날짜") {
                    TextField("yyyy-MM-dd", text: $draft.dateKey)
                        .autocorrectionDisabled()
                }
                Section("출발지") {
                    TextField("출발지", text: $draft.departure)
                }
                Section("거래처") {
                    ForEach(0..<3, id: \.self) { index in
                        TextField("거래처 \(index + 1)", text: clientBinding(index))
                    }
                    TextField("거래처주행거리 km", text: $clientKmText)
                        .keyboardType(.numberPad)
                }
                Section("최종도착지") {
                    TextField("집 또는 사무실 (복귀 안 했으면 비움)", text: $draft.destName)
                    TextField("도착지주행거리 km", text: $destKmText)
                        .keyboardType(.numberPad)
                }
                Section {
                    Toggle("확정", isOn: $draft.confirmed)
                        .tint(DriveTheme.green)
                }
            }
            .scrollContentBackground(.hidden)
            .background(DriveTheme.background)
            .tint(DriveTheme.blue)
            .navigationTitle("외근 기록 수정")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("취소") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("저장") {
                        draft.clients = draft.clients.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                        draft.clientKm = Int(clientKmText)
                        draft.destKm = draft.destName.isEmpty ? nil : Int(destKmText)
                        onSave(draft)
                        dismiss()
                    }
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func clientBinding(_ index: Int) -> Binding<String> {
        Binding(get: {
            index < draft.clients.count ? draft.clients[index] : ""
        }, set: { newValue in
            while draft.clients.count <= index { draft.clients.append("") }
            draft.clients[index] = newValue
        })
    }
}


// MARK: - 차계부 파일 미리보기

private struct LogbookPreviewView: View {
    @Environment(\.dismiss) private var dismiss
    let year: Int
    let month: Int
    let dayLogs: [DayLog]

    private var totalKm: Int { dayLogs.reduce(0) { $0 + ($1.totalKm ?? 0) } }

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    headerRow
                    ForEach(dayLogs) { dayLog in
                        previewRow(dayLog)
                    }
                    if dayLogs.isEmpty {
                        Text("이 달 외근 기록이 없어요")
                            .font(.system(size: 14))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .padding(16)
                    }
                    HStack(spacing: 16) {
                        Text("총 외근횟수: \(dayLogs.count)")
                        Text("합계 \(totalKm)km")
                    }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                    .padding(16)
                }
                .padding(16)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .navigationTitle("차계부 파일 미리보기")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("닫기") { dismiss() }
                }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private var headerRow: some View {
        HStack(spacing: 0) {
            cell("날짜", width: 52, header: true)
            cell("출발지", width: 92, header: true)
            cell("거래처 1", width: 110, header: true)
            cell("거래처 2", width: 92, header: true)
            cell("거래처 3", width: 92, header: true)
            cell("거래처거리", width: 76, header: true)
            cell("최종도착지", width: 92, header: true)
            cell("도착거리", width: 70, header: true)
            cell("합계", width: 60, header: true)
        }
        .background(DriveTheme.cardRaised)
    }

    private func previewRow(_ dayLog: DayLog) -> some View {
        let day = Int(dayLog.dateKey.split(separator: "-").last ?? "") ?? 0
        return HStack(spacing: 0) {
            cell("\(month)/\(day)", width: 52)
            cell(dayLog.departure, width: 92)
            cell(client(dayLog, 0), width: 110)
            cell(client(dayLog, 1), width: 92)
            cell(client(dayLog, 2), width: 92)
            cell(dayLog.clientKm.map(String.init) ?? "", width: 76)
            cell(dayLog.destName, width: 92)
            cell(dayLog.destKm.map(String.init) ?? "", width: 70)
            cell(dayLog.totalKm.map(String.init) ?? "", width: 60)
        }
        .overlay(alignment: .bottom) { DriveHairline() }
    }

    private func client(_ dayLog: DayLog, _ index: Int) -> String {
        index < dayLog.clients.count ? dayLog.clients[index] : ""
    }

    private func cell(_ text: String, width: CGFloat, header: Bool = false) -> some View {
        Text(text)
            .font(.system(size: 13, weight: header ? .bold : .regular))
            .foregroundStyle(header ? DriveTheme.textSecondary : DriveTheme.textPrimary)
            .lineLimit(2)
            .frame(width: width, alignment: .leading)
            .padding(.horizontal, 6)
            .padding(.vertical, 10)
    }
}
