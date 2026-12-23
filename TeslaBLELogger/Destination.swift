import Foundation
import SwiftUI
import CoreLocation
import UIKit
#if canImport(KNSDK)
import KNSDK
#endif

/// 목적지 검색 결과 한 건. 카카오 장소 검색에서 온 결과를 담는다.
struct DestinationPlace: Identifiable, Equatable, Codable {
    var name: String
    var roadAddress: String
    var lotAddress: String
    var latitude: Double
    var longitude: Double

    var id: String { "\(name)|\(latitude)|\(longitude)" }
    var address: String { roadAddress.isEmpty ? lotAddress : roadAddress }
    /// 목록·요약의 부제로 쓸 주소(0.7.152). 주소 검색 결과처럼 이름이 도로명 주소와 같으면
    /// 같은 문장이 두 번 보이지 않게 지번 주소를 보여 준다. 번지가 없이 도로명만 맞은 결과는
    /// `도로명`, 동·읍·면 이름만 맞은 결과는 `지역`으로 알려 준다.
    var subtitle: String {
        let road = roadAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let lot = lotAddress.trimmingCharacters(in: .whitespacesAndNewlines)
        let primary = address
        if name == primary {
            if !road.isEmpty && !lot.isEmpty && lot != road { return lot }
            if road.isEmpty { return "지역" }
            if lot.isEmpty { return "도로명" }
        }
        return primary
    }
}

enum TripPurpose: String, Codable, CaseIterable {
    case business
    case personal
    var label: String { self == .business ? "업무용" : "개인용" }
}

enum StopKind: String, Codable {
    case place
    case home
    case company
}

/// 전송할 정차지 한 곳(경유지 또는 최종 목적지).
struct StopDraft: Identifiable, Equatable, Codable {
    var id = UUID()
    var place: DestinationPlace
    var kind: StopKind = .place
    /// 거래처 여부(구버전 저장값 호환용). 업무용 토글과 함께 맞춘다.
    var isClient: Bool = false
    var clientName: String = ""
    /// 업무용 토글(0.7.147). 기본은 꺼짐=개인용이고, 업무용일 때만 켠다.
    /// 구버전 저장값에는 없을 수 있어 옵셔널이다. nil이면 거래처였던 장소만 켜진 것으로 본다.
    var isBusiness: Bool? = nil
    /// 카카오 추천경로에서 자동 등록한 경유지인지. 경로를 따라가기 위한 지점으로만 쓴다.
    var isAutoRouteWaypoint: Bool? = nil

    var businessOn: Bool { isBusiness ?? (kind == .place && isClient) }
    /// 업무용으로 켠 장소만 차계부 거래처 칸에 업체명이 들어간다.
    /// 끈 경유지는 별도 표기 없이, 업무 경로면 거리만 포함된다(단순 경유).
    var effectiveIsClient: Bool { kind == .place && businessOn }

    mutating func setBusiness(_ on: Bool) {
        isBusiness = on
        isClient = on && kind == .place
        if on, kind == .place,
           clientName.trimmingCharacters(in: .whitespaces).isEmpty {
            clientName = place.name
        }
    }
    var effectiveClientName: String {
        guard effectiveIsClient else { return "" }
        let trimmed = clientName.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? place.name : trimmed
    }
}

/// 전송 기록 한 건. 차계부 연동 규칙을 그대로 담는다.
/// - 업무용만 차계부 기록 대상이다.
/// - 거래처만 이름이 기록되고, 단순 경유는 거리만 포함된다.
/// - 집/회사는 거래처 칸에 들어가지 않는다.
/// - stopIndex/stopCount로 경유지 순서를 복원할 수 있다.
struct SendRecord: Identifiable, Codable {
    var id = UUID()
    var groupId: UUID
    var sentAt: Date
    var stopIndex: Int          // 0부터. 마지막이 최종 목적지
    var stopCount: Int
    var isWaypoint: Bool
    var autoSwitch: Bool
    var purpose: TripPurpose
    var kind: StopKind
    var placeName: String
    var roadAddress: String
    var lotAddress: String
    var latitude: Double
    var longitude: Double
    var isClient: Bool
    var clientName: String
    /// 내비 모드(KNNaviView) 안에서 직접 고른 목적지·경유지인지(0.7.118).
    /// 차량 BLE로 보낸 기록이 아니라 앱 내비(KNSDK)가 경로의 기준이므로
    /// 차 목적지와 어긋나도 앱 길안내·주행기록 연결을 지우지 않는다.
    var naviPicked: Bool? = nil

    /// 차계부에 기록되는가 (업무용만).
    var logbookIncluded: Bool { purpose == .business }
    /// 차계부 거래처 칸에 들어가는 이름. 거래처가 아니면 빈칸.
    var logbookClientName: String {
        guard logbookIncluded, kind == .place, isClient else { return "" }
        return clientName
    }
    var address: String { roadAddress.isEmpty ? lotAddress : roadAddress }
    var place: DestinationPlace {
        DestinationPlace(name: placeName, roadAddress: roadAddress,
                         lotAddress: lotAddress, latitude: latitude, longitude: longitude)
    }
}

enum KakaoPlaceSearch {
    private struct Response: Decodable {
        struct Document: Decodable {
            var place_name: String
            var road_address_name: String
            var address_name: String
            var x: String
            var y: String
        }
        var documents: [Document]
    }

    /// 주소 검색 결과를 검색 목록 맨 앞에 보여 주는 최대 개수.
    private static let addressHitLimit = 5

    /// Kakao Local 키워드 검색 + 주소(도로명·지번) 검색(0.7.152).
    /// 키워드 결과는 페이지당 최대 15개라 2페이지를 모아 최대 30개를 일치도(정확도)순으로 돌려주고,
    /// 주소 검색 결과는 가장 직접적인 일치라 앞쪽에 둔다. 같은 자리(좌표)의 결과는 하나만 남긴다.
    static func search(keyword: String, apiKey: String, near: (lat: Double, lon: Double)?) async throws -> [DestinationPlace] {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        // 주소 검색은 키워드 검색과 동시에 보낸다. 실패해도 키워드 결과는 그대로 쓴다.
        async let addressResult = addressHits(address: trimmed, apiKey: apiKey)
        var all: [DestinationPlace] = []
        for page in 1...2 {
            let places = try await fetchPage(keyword: keyword, apiKey: apiKey, near: near, page: page)
            all.append(contentsOf: places)
            if places.count < 15 { break }
        }
        let addressPlaces = await addressResult

        // 같은 자리로 볼 좌표 차이(위도·경도 각각 약 5자리, 3m 안팎). 주소 결과와 키워드 결과가
        // 같은 곳을 가리키면 하나만 남긴다. 카카오가 같은 건물이라도 몇 m씩 다르게 주기도 해서
        // 반올림 대신 차이로 비교한다.
        func sameSpot(_ a: DestinationPlace, _ b: DestinationPlace) -> Bool {
            abs(a.latitude - b.latitude) < 0.00003 && abs(a.longitude - b.longitude) < 0.00003
        }
        var merged: [DestinationPlace] = []
        // 주소 검색 결과를 맨 앞에 둔다. 이름·좌표가 같은 결과는 하나만 남긴다.
        for place in addressPlaces {
            if merged.contains(where: { $0.id == place.id || sameSpot($0, place) }) { continue }
            merged.append(place)
        }

        // 키워드 결과: 기존처럼 id 중복을 빼고, 주소 결과와 같은 자리면 주소 결과만 남긴다.
        // 일치도순: 이름 정확 일치 > 검색어로 시작 > 이름에 포함 > 주소만 매칭.
        // 같은 등급에서는 짧은 이름 우선, 그 다음 카카오 정확도 순서 유지.
        // 거리순 정렬은 하지 않는다(거리 표시는 화면에서만).
        var seen = Set<String>()
        var unique: [DestinationPlace] = []
        for place in all {
            if merged.contains(where: { sameSpot($0, place) }) { continue }
            if seen.insert(place.id).inserted { unique.append(place) }
        }
        let query = trimmed.replacingOccurrences(of: " ", with: "")
        func rank(_ place: DestinationPlace) -> Int {
            let name = place.name.replacingOccurrences(of: " ", with: "")
            if name == query { return 0 }
            if name.hasPrefix(query) { return 1 }
            if name.contains(query) { return 2 }
            let address = (place.roadAddress + place.lotAddress)
                .replacingOccurrences(of: " ", with: "")
            if address.contains(query) { return 3 }
            return 4
        }
        let sorted = unique.enumerated().sorted { a, b in
            let ra = rank(a.element), rb = rank(b.element)
            if ra != rb { return ra < rb }
            if a.element.name.count != b.element.name.count {
                return a.element.name.count < b.element.name.count
            }
            return a.offset < b.offset
        }.map(\.element)
        let remaining = max(30 - merged.count, 0)
        return merged + Array(sorted.prefix(remaining))
    }

    /// 주소 검색 결과를 앞쪽에 섞기 위한 도우미. 주소 검색이 실패(HTTP 오류·시간 초과 등)해도
    /// 전체 검색은 키워드 결과로 계속되도록 오류를 삼키고 빈 배열을 돌려준다.
    private static func addressHits(address: String, apiKey: String) async -> [DestinationPlace] {
        guard !address.isEmpty else { return [] }
        do {
            return try await searchAddresses(address: address, apiKey: apiKey, limit: addressHitLimit)
        } catch {
            return []
        }
    }

    private struct AddressResponse: Decodable {
        struct Document: Decodable {
            struct Address: Decodable { var address_name: String }
            var address_name: String
            var x: String
            var y: String
            var address: Address?
            var road_address: Address?
        }
        var documents: [Document]
    }

    /// Kakao Local 주소 검색(도로명·지번 모두). 검색어가 주소일 때 후보를 최대 limit개 돌려준다.
    /// 응답 문서에 도로명 주소가 있으면 이름·도로명 주소로 쓰고, 없으면 지번 주소를 쓴다.
    /// 지번 주소만 있는 문서도 지번 주소를 이름으로 보여 준다.
    static func searchAddresses(address: String, apiKey: String, limit: Int = 5,
                                timeout: TimeInterval = 6) async throws -> [DestinationPlace] {
        var components = URLComponents(string: "https://dapi.kakao.com/v2/local/search/address.json")!
        components.queryItems = [
            URLQueryItem(name: "query", value: address),
            URLQueryItem(name: "size", value: String(max(1, min(limit, 30)))),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("KakaoAK \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = timeout
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "KakaoAddressSearch", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "카카오 주소 검색 실패 (HTTP \(code)). 키를 확인하세요"])
        }
        let decoded = try JSONDecoder().decode(AddressResponse.self, from: data)
        return decoded.documents.compactMap { doc in
            guard let lat = Double(doc.y), let lon = Double(doc.x) else { return nil }
            let road = doc.road_address?.address_name ?? ""
            let lot = doc.address?.address_name ?? (road.isEmpty ? doc.address_name : "")
            let name = road.isEmpty ? lot : road
            guard !name.isEmpty else { return nil }
            return DestinationPlace(
                name: name,
                roadAddress: road,
                lotAddress: lot,
                latitude: lat, longitude: lon)
        }
    }

    /// Kakao Local 주소 검색으로 주소 한 줄을 좌표로 바꾼다.
    /// 집처럼 좌표를 모르는 장소도 주소만 입력하면 쓸 수 있게 한다.
    static func geocode(address: String, apiKey: String) async throws -> DestinationPlace {
        let places = try await searchAddresses(address: address, apiKey: apiKey, limit: 1)
        guard let first = places.first else {
            throw NSError(domain: "KakaoAddressSearch", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "주소를 찾지 못했어요. 도로명주소를 정확히 입력하세요"])
        }
        return first
    }

    private struct CoordAddressResponse: Decodable {
        struct Document: Decodable {
            struct Address: Decodable { var address_name: String }
            var road_address: Address?
            var address: Address?
        }
        var documents: [Document]
    }

    /// 좌표를 주소로 바꾼다. 좌표만 남은 구간의 추정 표시에 쓴다.
    static func reverseAddress(latitude: Double, longitude: Double, apiKey: String) async throws -> String {
        var components = URLComponents(string: "https://dapi.kakao.com/v2/local/geo/coord2address.json")!
        components.queryItems = [
            URLQueryItem(name: "x", value: String(longitude)),
            URLQueryItem(name: "y", value: String(latitude)),
        ]
        var request = URLRequest(url: components.url!)
        request.setValue("KakaoAK \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "KakaoCoordAddress", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "카카오 주소 변환 실패 (HTTP \(code))"])
        }
        let decoded = try JSONDecoder().decode(CoordAddressResponse.self, from: data)
        guard let doc = decoded.documents.first,
              let name = doc.road_address?.address_name ?? doc.address?.address_name else {
            throw NSError(domain: "KakaoCoordAddress", code: 0,
                          userInfo: [NSLocalizedDescriptionKey: "주소를 찾지 못했어요"])
        }
        return name
    }

    private static func fetchPage(keyword: String, apiKey: String, near: (lat: Double, lon: Double)?, page: Int) async throws -> [DestinationPlace] {
        var components = URLComponents(string: "https://dapi.kakao.com/v2/local/search/keyword.json")!
        var items = [
            URLQueryItem(name: "query", value: keyword),
            URLQueryItem(name: "size", value: "15"),
            URLQueryItem(name: "page", value: String(page)),
        ]
        if let near {
            items.append(URLQueryItem(name: "x", value: String(near.lon)))
            items.append(URLQueryItem(name: "y", value: String(near.lat)))
            items.append(URLQueryItem(name: "sort", value: "accuracy"))
        }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.setValue("KakaoAK \(apiKey)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "KakaoPlaceSearch", code: code,
                          userInfo: [NSLocalizedDescriptionKey: "카카오 검색 실패 (HTTP \(code)). 키를 확인하세요"])
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        return decoded.documents.compactMap { doc in
            guard let lat = Double(doc.y), let lon = Double(doc.x) else { return nil }
            return DestinationPlace(name: doc.place_name, roadAddress: doc.road_address_name,
                                    lotAddress: doc.address_name, latitude: lat, longitude: lon)
        }
    }
}

/// CarServer.Action protobuf를 직접 인코딩한다.
/// vendored proto에는 내비게이션 필드가 없어서 wire format으로 만든다.
/// - VehicleAction.navigationWaypointsRequest = field 90
///   { 1: waypoints(string) }
/// 실차 검증된 목적지 전송 형식은 field 90의 `location:위도|경도|encodeURIComponent(이름)` 하나다.
enum NavigationActionEncoder {
    /// NavigationWaypointsRequest(field 90).
    /// proto는 `string waypoints = 1` 한 칸이고, 항목은 쉼표로 이어 붙인 한 문자열이다.
    /// (`"location:위도|경도|이름"` — 마지막 항목이 최종 목적지, 앞은 경유지)
    /// 예전처럼 항목마다 field 1을 따로 실으면 같은 필드가 여러 번 나가 마지막 항목만 남는다.
    /// 0.7.111부터 경유지 자동 전환이 꺼져 있을 때는 경유지+최종 목적지 전체를
    /// 이렇게 한 문자열에 담아 한 번에 보낸다(TeslaBLEService.sendDestinations).
    static func waypoints(_ entries: [String]) -> Data {
        let values = entries
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        var inner = Data()
        if !values.isEmpty { inner.append(stringField(1, values.joined(separator: ","))) }
        return action(vehicleActionField: 90, inner: inner)
    }

    /// Tesdrive 4.3.3과 같은 field 90 `location:` 형식(2026-12-18 조사 결과).
    /// `location:<위도>|<경도>|<퍼센트 인코딩한 이름>` — 이름이 없으면 좌표만 쓴다.
    /// trip_plan_options(field 2)·order 필드는 싣지 않는다.
    static func waypointsLocation(name: String, latitude: Double, longitude: Double) -> Data {
        waypoints([locationString(name: name, latitude: latitude, longitude: longitude)])
    }

    /// `location:위도|경도|이름` 문자열. 이름은 JS `encodeURIComponent`와 같은 규칙으로 인코딩한다.
    /// (`CharacterSet.alphanumerics`는 한글을 남기므로 쓰지 않는다)
    static func locationString(name: String, latitude: Double, longitude: Double) -> String {
        var value = "location:\(latitude)|\(longitude)"
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty,
           let encoded = trimmed.addingPercentEncoding(withAllowedCharacters: uriComponentAllowed) {
            value += "|\(encoded)"
        }
        return value
    }

    /// JS `encodeURIComponent`가 인코딩하지 않는 문자들. 한글·공백·`|`·`,`는 모두 인코딩된다.
    static let uriComponentAllowed = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")

    private static func action(vehicleActionField: UInt64, inner: Data) -> Data {
        var action = Data()
        action.append(lengthDelimitedField(2, lengthDelimitedField(vehicleActionField, inner)))
        return action
    }

    private static func varint(_ value: UInt64) -> Data {
        var value = value
        var out = Data()
        repeat {
            var byte = UInt8(value & 0x7F)
            value >>= 7
            if value > 0 { byte |= 0x80 }
            out.append(byte)
        } while value > 0
        return out
    }

    private static func tag(_ field: UInt64, _ wireType: UInt64) -> Data {
        varint((field << 3) | wireType)
    }

    private static func lengthDelimitedField(_ field: UInt64, _ payload: Data) -> Data {
        tag(field, 2) + varint(UInt64(payload.count)) + payload
    }

    private static func stringField(_ field: UInt64, _ value: String) -> Data {
        lengthDelimitedField(field, Data(value.utf8))
    }
}

// MARK: - 목적지 탭 (시안 1: 검색 · 집/회사 · 업무/거래처 · 검색 결과)

/// 출근/퇴근 경로 프리셋(0.7.136). 회사 버튼은 출근 경로(0.7.137), 집 버튼은 퇴근 경로(0.7.150)를
/// 빠르게 두 번 눌러 연다. 경유지는 최대 두 곳까지 순서대로 저장하고(0.7.151), 전송할 때 최종 목적지는
/// 방향에 따라 항상 회사 또는 집, 경유지 자동 전환은 항상 켜짐이며 전환 거리는 1~5km 슬라이더로 정한다(0.7.154).
struct CommuteRoutePreset: Codable, Equatable {
    /// 저장할 수 있는 경유지 최대 개수(0.7.151).
    static let maxWaypoints = 2
    /// 즐겨찾기 자동 전환 거리 범위(km): 1~5km, 0.5km 간격(0.7.154).
    static let autoSwitchKmRange: ClosedRange<Double> = 1.0...5.0
    static let defaultAutoSwitchKm: Double = 2.0
    var waypoints: [StopDraft]
    /// 출근 즐겨찾기는 항상 개인용으로 고정한다(0.7.138).
    /// 기존 JSON에 업무용이 저장돼 있어도 읽을 때 개인용으로 취급한다.
    var purpose: TripPurpose
    /// 자동 전환 거리(km). 기본 2km이고 1~5km 범위로 클램핑한다(0.7.154).
    var autoSwitchKm: Double

    init(waypoints: [StopDraft], purpose: TripPurpose = .personal, autoSwitchKm: Double = 2.0) {
        self.waypoints = Self.sanitize(waypoints)
        self.purpose = .personal
        self.autoSwitchKm = Self.clampAutoSwitchKm(autoSwitchKm)
    }

    /// 1~5km 범위로 맞추고 0.5km 간격으로 반올림한다(0.7.154).
    static func clampAutoSwitchKm(_ km: Double) -> Double {
        let value = km.isFinite ? km : defaultAutoSwitchKm
        let snapped = (value * 2).rounded() / 2
        return min(max(snapped, autoSwitchKmRange.lowerBound), autoSwitchKmRange.upperBound)
    }

    /// 경유지 한 곳만 넘기던 기존 호출 호환용(0.7.151).
    init(waypoint: StopDraft, purpose: TripPurpose = .personal) {
        self.init(waypoints: [waypoint], purpose: purpose)
    }

    /// 거래처·단순 경유 구분을 없앴으므로 경유지는 단순 경유로 정리하고 최대 두 곳만 남긴다.
    private static func sanitize(_ list: [StopDraft]) -> [StopDraft] {
        list.prefix(maxWaypoints).map { stop in
            var normalized = stop
            normalized.isBusiness = false
            normalized.isClient = false
            normalized.clientName = ""
            return normalized
        }
    }

    enum CodingKeys: String, CodingKey {
        case waypoints, waypoint, purpose, autoSwitchKm
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // 0.7.151부터 `waypoints` 배열로 저장한다. 기존 저장값(단일 `waypoint` 키)은
        // 한 곳짜리 배열로 읽어 기존 출근/퇴근 프리셋이 사라지지 않게 한다.
        var decoded: [StopDraft] = []
        if let list = try container.decodeIfPresent([StopDraft].self, forKey: .waypoints) {
            decoded = list
        } else if let single = try container.decodeIfPresent(StopDraft.self, forKey: .waypoint) {
            decoded = [single]
        }
        let sanitized = Self.sanitize(decoded)
        guard !sanitized.isEmpty else {
            throw DecodingError.dataCorruptedError(forKey: .waypoints, in: container,
                                                   debugDescription: "저장된 경유지가 없습니다")
        }
        waypoints = sanitized
        // 기존에 `.business`로 저장된 JSON이 있어도 출근 즐겨찾기는 개인용으로 취급한다(0.7.138).
        purpose = .personal
        // 0.7.154부터 저장된 전환 거리를 그대로 읽는다. 키가 없거나 범위 밖 값이면 기본 2km·1~5km로 맞춘다.
        let savedKm = try container.decodeIfPresent(Double.self, forKey: .autoSwitchKm) ?? Self.defaultAutoSwitchKm
        autoSwitchKm = Self.clampAutoSwitchKm(savedKm)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.sanitize(waypoints), forKey: .waypoints)
        try container.encode(purpose, forKey: .purpose)
        try container.encode(autoSwitchKm, forKey: .autoSwitchKm)
    }
}

/// 출근(회사) / 퇴근(집) 방향별로 문구·최종 목적지·아이콘을 고른다(0.7.150).
/// 경유지 최대 두 곳 + 최종 목적지(회사/집) + 1~5km 자동 전환 거리 규칙은 두 방향이 같다.
enum CommuteDirection: String, Identifiable {
    case toWork
    case toHome

    var id: String { rawValue }

    /// 최종 목적지의 StopKind.
    var kind: StopKind { self == .toWork ? .company : .home }

    var title: String { self == .toWork ? "출근 경로" : "퇴근 경로" }

    var subtitle: String {
        self == .toWork ? "경유지 최대 두 곳을 거쳐 회사로 가요 · 자동 전환 거리 설정"
                        : "경유지 최대 두 곳을 거쳐 집으로 가요 · 자동 전환 거리 설정"
    }

    var sendButtonTitle: String { self == .toWork ? "출근 경로 전송" : "퇴근 경로 전송" }
    var saveButtonTitle: String { self == .toWork ? "출근 경로 저장" : "퇴근 경로 저장" }
    var searchPlaceholder: String { self == .toWork ? "출근 경유지 검색" : "퇴근 경유지 검색" }

    var finalLabel: String { self == .toWork ? "회사" : "집" }
    var finalIcon: String { self == .toWork ? "building.2.fill" : "house.fill" }

    var missingAddressHint: String {
        self == .toWork ? "회사 주소가 설정돼 있어야 전송할 수 있어요"
                        : "집 주소가 설정돼 있어야 전송할 수 있어요"
    }

    var doubleTapHint: String { self == .toWork ? "두 번 누르면 출근 경로" : "두 번 누르면 퇴근 경로" }
}

/// 경유지 카드의 화면 좌표(같은 목록 좌표계 기준)를 모아 드래그 순서 변경에 쓴다(0.7.144).
private struct WaypointCardFrameKey: PreferenceKey {
    static var defaultValue: [UUID: CGRect] = [:]
    static func reduce(value: inout [UUID: CGRect], nextValue: () -> [UUID: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

struct DestinationView: View {
    @EnvironmentObject var model: AppModel
    @State private var keyword = ""
    /// 경유지 순서 드래그 상태(0.7.144).
    @State private var draggingWaypointID: UUID?
    @State private var draggingWaypointTranslation: CGFloat = 0
    @State private var waypointFrames: [UUID: CGRect] = [:]
    @State private var dragStartFrames: [UUID: CGRect] = [:]
    private static let waypointDragSpace = "destination-waypoints"
    @State private var results: [DestinationPlace] = []
    @State private var searching = false
    @State private var finalStop: StopDraft?
    @State private var waypoints: [StopDraft] = []
    @State private var autoSwitch = true
    /// 경유지 자동 전환 거리(km). 설정에 저장해 다음 경로에도 이어진다(2~10km).
    @AppStorage(DriveSettingsKey.waypointAutoSwitchKm) private var autoSwitchKm = 2.0
    /// 고속도로 경유지 자동 전환 거리(km). 기본 5km, 범위 2~10km.
    @AppStorage(DriveSettingsKey.highwayWaypointAutoSwitchKm) private var highwayWaypointAutoSwitchKm = 5.0
    @State private var highwaySwitchSettingsExpanded = false
    /// 카카오 추천경로 경유지 자동 등록. 켜면 전송 전에 추천경로 중간 지점을
    /// 경유지로 끼워 넣고 자동 전환으로 보낸다.
    @AppStorage(DriveSettingsKey.autoRouteWaypoints) private var autoRouteWaypoints = false
    @State private var planningAutoRoute = false
    /// 추천경로 확인 팝업에 띄울 추천경로 계획. 확인 후 전송한다.
    @State private var pendingRoutePlan: PendingRoutePlan?
    /// 추천경로 자동 등록을 건너뛴 이유를 한 줄로 알려 주는 토스트.
    @State private var routeToast: String?
    @State private var routeToastSeq = 0
    @State private var addingWaypoint = false
    @State private var showSearchResults = false
    @State private var scrollRequest: String?
    @State private var highlightedWaypointID: UUID?
    /// 현재 최종 목적지를 한 번만 자동으로 채웠는지. 해제하면 다시 채우지 않는다.
    @State private var didPrefillFinalStop = false
    @FocusState private var searchFocused: Bool
    /// 열려 있는 경로 시트의 방향(출근/퇴근). nil이면 닫힘(0.7.150).
    @State private var commuteDirection: CommuteDirection?
    /// 사용법 · 기능 안내 시트 표시.
    @State private var showGuide = false
    /// 집·회사 버튼 빠른 더블 탭 판정용(0.7.137): 버튼별 마지막 첫 탭 시각과 예약된 원탭 동작.
    @State private var lastTapAt: [StopKind: Date] = [:]
    @State private var pendingTap: [StopKind: DispatchWorkItem] = [:]
    /// 출근 경로 프리셋(기존 키 유지 — 저장된 출근 프리셋 보존).
    @AppStorage("commuteRoutePresetJSON") private var commutePresetJSON = ""
    /// 퇴근 경로 프리셋(0.7.150).
    @AppStorage("commuteRoutePresetHomeJSON") private var commutePresetHomeJSON = ""

    private func commutePreset(for direction: CommuteDirection) -> CommuteRoutePreset? {
        let text = direction == .toWork ? commutePresetJSON : commutePresetHomeJSON
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CommuteRoutePreset.self, from: data)
    }

    private func saveCommutePreset(_ preset: CommuteRoutePreset, for direction: CommuteDirection) {
        guard let data = try? JSONEncoder().encode(preset),
              let text = String(data: data, encoding: .utf8) else { return }
        if direction == .toWork { commutePresetJSON = text } else { commutePresetHomeJSON = text }
    }

    private func clearCommutePreset(for direction: CommuteDirection) {
        if direction == .toWork { commutePresetJSON = "" } else { commutePresetHomeJSON = "" }
    }

    /// 최하단에 고정 표시하는 경로 요약.
    private var routeSummaryText: String? {
        guard let finalStop else { return nil }
        if waypoints.isEmpty {
            return "목적지: \(finalStop.place.name)"
        }
        var parts = waypoints.enumerated().map { index, stop in
            waypoints.count == 1
                ? "경유지: \(stop.place.name)"
                : "경유지 \(index + 1): \(stop.place.name)"
        }
        parts.append("목적지: \(finalStop.place.name)")
        return parts.joined(separator: " → ")
    }

    private var hasSearchKey: Bool {
        !model.kakaoKey.isEmpty
    }

    private var searchEnabled: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasSearchKey && !searching
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        HStack(alignment: .top, spacing: 8) {
                            DriveScreenHeader(title: "목적지", subtitle: "검색해서 차량으로 바로 전송해요")
                            Button {
                                showGuide = true
                            } label: {
                                Image(systemName: "questionmark.circle")
                                    .font(.system(size: 22, weight: .semibold))
                                    .foregroundStyle(DriveTheme.textSecondary)
                                    .frame(width: 40, height: 40)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("사용법 · 기능 안내")
                            .padding(.top, 4)
                        }
                        if model.hasActiveRoute {
                            activeRouteCard
                        }
                        searchCard
                            .id("search")
                        homeCompanyRow
                        selectedStopBlock
                        waypointCards
                        searchResultsSection
                        sendSection
                        recentSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                    .animation(.easeInOut(duration: 0.22), value: waypoints.count)
                    .animation(.easeInOut(duration: 0.22), value: finalStop?.id)
                }
                // 핸들을 끌어 경유지 순서를 바꾸는 동안에는 스크롤이 같이 움직이지 않게 막는다(0.7.144).
                .scrollDisabled(draggingWaypointID != nil)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: scrollRequest) { target in
                    guard let target else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                        scrollRequest = nil
                    }
                }
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { routeSummaryBar }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $commuteDirection) { direction in
                CommuteRouteSheet(
                    direction: direction,
                    preset: commutePreset(for: direction),
                    onSave: { preset in saveCommutePreset(preset, for: direction) },
                    onDelete: { clearCommutePreset(for: direction) },
                    onLoad: { preset in loadCommutePreset(preset, direction: direction, send: false) },
                    onSend: { preset in loadCommutePreset(preset, direction: direction, send: true) }
                )
                .environmentObject(model)
                .presentationDetents([.large])
            }
            .sheet(item: $pendingRoutePlan) { pending in
                RouteCompareSheet(pending: pending,
                                  onSend: {
                    pendingRoutePlan = nil
                    model.sendRoute(waypoints: pending.mergedWaypoints, final: pending.finalStop,
                                    purpose: .personal, autoSwitch: true,
                                    autoSwitchKm: pending.switchKm)
                },
                                  onSendWithoutAuto: {
                    pendingRoutePlan = nil
                    model.sendRoute(waypoints: pending.manualWaypoints, final: pending.finalStop,
                                    purpose: .personal, autoSwitch: autoSwitch,
                                    autoSwitchKm: autoSwitchKm)
                },
                                  onCancel: {
                    pendingRoutePlan = nil
                })
                .presentationDetents([.large])
            }
            .onAppear {
                model.startLocationForDestination()
                // 목적지 하나로 주행 중이면 지금 가는 곳을 최종 목적지로 채워 둔다.
                // 경유지만 검색해 추가하고 "경유지부터 전송"을 누르면,
                // 경유지에서 설정한 거리 전에 최종 목적지로 자동 전환된다.
                if !didPrefillFinalStop, finalStop == nil,
                   let current = model.currentFinalStopForWaypoint() {
                    finalStop = current.stop
                    didPrefillFinalStop = true
                }
            }
        }
        .sheet(isPresented: $showGuide) {
            WaypointGuideSheet()
        }
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .top) {
            routeToastBanner
        }
        .animation(.easeInOut(duration: 0.2), value: routeToast)
    }

    // MARK: - 진행 중 경로

    private var activeRouteCard: some View {
        DriveCard(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text("진행 중 경로")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
            }
            Text(model.activeRouteText)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
            DrivePrimaryButton(title: model.activeRouteIsBatch ? "다음 목적지로 전환" : "다음 목적지 전송",
                               tint: DriveTheme.blue,
                               enabled: !model.isSendingDestination) {
                model.sendNextStop()
            }
            DriveTextButton(title: "경로 취소", tint: DriveTheme.red) {
                model.cancelRoute()
            }
        }
    }

    // MARK: - 검색

    private var searchCard: some View {
        DriveCard(spacing: 10) {
            if addingWaypoint {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text("경유지 추가 중 — 검색해서 경유지를 선택하세요")
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DriveTheme.blue)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DriveTheme.textTertiary)
                    TextField(addingWaypoint ? "경유지 검색" : "장소·주소 검색", text: $keyword)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                        .font(.system(size: 15))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .tint(DriveTheme.blue)
                        .submitLabel(.search)
                        .onSubmit { runSearch() }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                            results = []
                            showSearchResults = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(DriveTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(DriveTheme.field)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                Button {
                    runSearch()
                } label: {
                    Text(searching ? "검색 중" : "검색")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)
                        .foregroundStyle(searchEnabled ? Color.white : DriveTheme.textTertiary)
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(searchEnabled ? DriveTheme.blue : DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!searchEnabled)
            }
            if !hasSearchKey {
                Text("설정에서 카카오 REST 키를 먼저 넣어 주세요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
            if waypoints.count < 5 {
                Button {
                    toggleAddingWaypoint()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: addingWaypoint ? "xmark.circle.fill" : "plus.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(addingWaypoint ? "경유지 추가 취소" : "경유지 추가 (최대 5개)")
                            .font(.system(size: 13, weight: .bold))
                    }
                    // 기본 상태는 "목적지 전송" 버튼과 같은 파란색 배경 + 흰색 글씨(0.7.115).
                    // 경유지 추가 중(취소)에는 카드 배경에 테두리로 구분한다.
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(addingWaypoint ? DriveTheme.cardRaised : DriveTheme.blue)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(addingWaypoint ? DriveTheme.stroke : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func runSearch() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, hasSearchKey, !searching else { return }
        searchFocused = false
        searching = true
        Task {
            let found = await model.searchPlaces(keyword: trimmed)
            results = found
            searching = false
            showSearchResults = !found.isEmpty
            if !found.isEmpty {
                scrollRequest = "results"
            }
        }
    }

    // MARK: - 집/회사

    private var homeCompanyRow: some View {
        HStack(spacing: 10) {
            homeCompanyCard(title: "집", icon: .home, kind: .home, enabled: model.homePlace != nil)
            homeCompanyCard(title: "회사", icon: .company, kind: .company,
                            enabled: model.companyPlace != nil)
        }
    }

    /// 글씨 없이 아이콘만 카드 중앙에 놓는다(높이 72pt · 아이콘 50pt).
    /// 미설정이면 비활성·투명도 유지, 접근성 라벨은 "집"/"회사".
    private func homeCompanyCard(title: String, icon: DestinationIcon,
                                 kind: StopKind, enabled: Bool) -> some View {
        let selected = finalStop?.kind == kind
        let card = DestinationIconView(icon: icon, size: 50)
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            // 선택된 집/회사는 눌린 상태임을 알 수 있게 파란 배경·테두리로 표시한다(0.7.115).
            .background(selected ? DriveTheme.blue.opacity(0.22) : DriveTheme.card)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? DriveTheme.blue : Color.clear, lineWidth: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .accessibilityLabel(title)
        // 집·회사 모두: 한 번 누르면 선택, 0.22초 안에 빠르게 두 번 누르면 해당 방향 경로 시트
        // (회사=출근 0.7.137, 집=퇴근 0.7.150).
        // SwiftUI 기본 onTapGesture(count: 2)는 판정 대기(약 0.35초)가 길어 원탭이 굼뜨므로
        // 탭 시각과 DispatchWorkItem으로 0.22초 창을 직접 판정한다.
        let direction: CommuteDirection = kind == .company ? .toWork : .toHome
        return AnyView(card
            .onTapGesture { handleHomeCompanyTap(kind: kind, enabled: enabled) }
            .accessibilityHint(direction.doubleTapHint))
    }

    /// 집·회사 버튼 탭 처리: 같은 버튼에 0.22초 안에 두 번째 탭이 오면 예약된 원탭(선택)을 취소하고
    /// 바로 해당 방향 경로 시트를 연다(0.7.137 / 0.7.150). 버튼별로 상태를 따로 둬서
    /// 회사 → 집처럼 다른 버튼을 빠르게 눌러도 시트가 잘못 열리지 않는다.
    private func handleHomeCompanyTap(kind: StopKind, enabled: Bool) {
        guard enabled else { return }
        let now = Date()
        if let last = lastTapAt[kind], now.timeIntervalSince(last) <= 0.22 {
            lastTapAt[kind] = nil
            pendingTap[kind]?.cancel()
            pendingTap[kind] = nil
            commuteDirection = kind == .company ? .toWork : .toHome
            return
        }
        lastTapAt[kind] = now
        pendingTap[kind]?.cancel()
        let work = DispatchWorkItem {
            // 더블 탭으로 이미 처리됐으면 예약된 원탭은 실행하지 않는다.
            guard lastTapAt[kind] != nil else { return }
            pendingTap[kind] = nil
            lastTapAt[kind] = nil
            selectHomeCompany(kind: kind)
        }
        pendingTap[kind] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    /// 출근/퇴근 프리셋을 목적지 화면에 불러오고, send면 바로 전송한다.
    /// 최종 목적지는 방향에 따라 회사/집, 자동 전환 켜짐, 전환 거리는 프리셋에 저장된 1~5km 값(0.7.154).
    private func loadCommutePreset(_ preset: CommuteRoutePreset, direction: CommuteDirection, send: Bool) {
        let place = direction == .toWork ? model.companyPlace : model.homePlace
        guard let place else { return }
        let final = StopDraft(place: place, kind: direction.kind, isClient: false, clientName: "")
        let km = CommuteRoutePreset.clampAutoSwitchKm(preset.autoSwitchKm)
        withAnimation(.easeInOut(duration: 0.25)) {
            finalStop = final
            waypoints = preset.waypoints
            // 출근·퇴근 즐겨찾기는 업무용 토글 없이 항상 개인용이다(0.7.138).
            autoSwitch = true
            autoSwitchKm = km
            addingWaypoint = false
            showSearchResults = false
        }
        searchFocused = false
        if send {
            model.sendRoute(waypoints: preset.waypoints, final: final,
                            purpose: .personal, autoSwitch: true,
                            autoSwitchKm: km)
        }
    }

    // MARK: - 선택한 목적지 · 업무/거래처

    @ViewBuilder
    private var selectedStopBlock: some View {
        if let stop = finalStop {
            destinationSummary(stop)
        }
    }

    private func destinationSummary(_ stop: StopDraft) -> some View {
        DriveCard(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: kindIcon(stop.kind))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text(kindTitle(stop.kind))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Button("해제") {
                    didPrefillFinalStop = true
                    withAnimation(.easeInOut(duration: 0.2)) { finalStop = nil }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DriveTheme.textTertiary)
                .buttonStyle(.plain)
            }
            Text(stop.place.name)
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(2)
            Text(stop.place.subtitle)
                .font(.system(size: 13))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private func kindIcon(_ kind: StopKind) -> String {
        switch kind {
        case .home: return "house.fill"
        case .company: return "building.2.fill"
        case .place: return "mappin"
        }
    }

    private func kindTitle(_ kind: StopKind) -> String {
        switch kind {
        case .home: return "집"
        case .company: return "회사"
        case .place: return "목적지"
        }
    }

    // MARK: - 경유지

    @ViewBuilder
    private var waypointCards: some View {
        // 0.7.144: '위로' 버튼 대신 오른쪽 드래그 핸들(≡)을 끌어 경유지 순서를 자유롭게 바꾼다.
        // 끄는 동안에는 카드를 손가락에 띄워 따라오게 하고(offset), 놓을 때 화면 좌표로
        // 새 순서를 계산해 waypoints 배열을 바꾼다. 배열 순서와 '경유지 1·2…' 번호가 바로 반영된다.
        VStack(spacing: 16) {
            ForEach(Array(waypoints.enumerated()), id: \.element.id) { index, stop in
                waypointCard(stop, index: index)
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: WaypointCardFrameKey.self,
                                value: [stop.id: proxy.frame(in: .named(Self.waypointDragSpace))])
                        }
                    )
                    .offset(y: draggingWaypointID == stop.id ? draggingWaypointTranslation : 0)
                    .scaleEffect(draggingWaypointID == stop.id ? 1.02 : 1)
                    .shadow(color: Color.black.opacity(draggingWaypointID == stop.id ? 0.45 : 0),
                            radius: draggingWaypointID == stop.id ? 14 : 0, y: 8)
                    .zIndex(draggingWaypointID == stop.id ? 2 : 0)
                    .opacity(draggingWaypointID == stop.id ? 0.96 : 1)
                    .animation(.easeInOut(duration: 0.16), value: draggingWaypointID)
                    .id("waypoint-\(stop.id.uuidString)")
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .coordinateSpace(name: Self.waypointDragSpace)
        .onPreferenceChange(WaypointCardFrameKey.self) { frames in
            waypointFrames = frames
        }
    }

    private func waypointCard(_ stop: StopDraft, index: Int) -> some View {
        DriveCard(spacing: 8) {
            HStack(spacing: 8) {
                Text("경유지 \(index + 1)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.green)
                Spacer(minLength: 8)
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(draggingWaypointID == stop.id ? DriveTheme.blue : DriveTheme.textSecondary)
                    .frame(width: 40, height: 32)
                    .contentShape(Rectangle())
                    .highPriorityGesture(waypointDragGesture(for: stop))
                    .accessibilityLabel("경유지 \(index + 1) 순서 바꾸기")
                    .accessibilityHint("끌어서 경유지 순서를 바꿉니다")
                Button("삭제") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        waypoints.removeAll { $0.id == stop.id }
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DriveTheme.red)
                .buttonStyle(.plain)
            }
            Text(stop.place.name)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(2)
            Text(stop.place.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(2)
        }
        .overlay(
            RoundedRectangle(cornerRadius: DriveTheme.radius, style: .continuous)
                .stroke(DriveTheme.blue, lineWidth: highlightedWaypointID == stop.id ? 2 : 0)
        )
    }

    /// 드래그 핸들의 순서 변경 제스처. 각 카드 중심(midY)과 손가락 위치를 비교해 놓을 위치를 정한다.
    private func waypointDragGesture(for stop: StopDraft) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.waypointDragSpace))
            .onChanged { value in
                if draggingWaypointID != stop.id {
                    guard draggingWaypointID == nil else { return }
                    draggingWaypointID = stop.id
                    dragStartFrames = waypointFrames
                    draggingWaypointTranslation = 0
                }
                draggingWaypointTranslation = value.translation.height
            }
            .onEnded { value in
                guard draggingWaypointID == stop.id else { return }
                let frames = dragStartFrames
                let targetY = value.location.y
                let fromIndex = waypoints.firstIndex(where: { $0.id == stop.id }) ?? 0
                let targetIndex = waypoints.reduce(0) { count, other in
                    guard other.id != stop.id, let frame = frames[other.id] else { return count }
                    return count + (frame.midY < targetY ? 1 : 0)
                }
                let clampedTarget = min(max(targetIndex, 0), max(waypoints.count - 1, 0))
                withAnimation(.easeInOut(duration: 0.2)) {
                    if clampedTarget != fromIndex, fromIndex < waypoints.count {
                        let moved = waypoints.remove(at: fromIndex)
                        waypoints.insert(moved, at: clampedTarget)
                    }
                    draggingWaypointID = nil
                    draggingWaypointTranslation = 0
                }
            }
    }

    // MARK: - 검색 결과

    /// 검색 결과 한 행 높이 56 + 구분선 1. 최대 5행까지만 보인다.
    private var searchResultsListHeight: CGFloat {
        let visible = min(results.count, 5)
        return CGFloat(visible * 56 + max(visible - 1, 0))
    }

    @ViewBuilder
    private var searchResultsSection: some View {
        if showSearchResults && !results.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("검색 결과 \(results.count)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.textSecondary)
                    Spacer(minLength: 8)
                    Button("접기") {
                        withAnimation(.easeInOut(duration: 0.2)) { showSearchResults = false }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .buttonStyle(.plain)
                }
                // 결과는 5개만 보이고 나머지는 목록 안에서 스크롤한다.
                // 새 검색이면 목록을 새로 만들어 스크롤이 맨 위에서 시작한다.
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, place in
                            Button {
                                select(place)
                            } label: {
                                searchResultRow(place)
                            }
                            .buttonStyle(.plain)
                            if index < results.count - 1 {
                                Rectangle()
                                    .fill(DriveTheme.stroke)
                                    .frame(height: 1)
                                    .padding(.leading, 60)
                            }
                        }
                    }
                }
                .id(results.map(\.id).joined(separator: "\n"))
                .frame(height: searchResultsListHeight)
                .background(DriveTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .id("results")
        }
    }

    private func searchResultRow(_ place: DestinationPlace) -> some View {
        let selected = finalStop?.place.id == place.id
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? DriveTheme.blue : DriveTheme.cardRaised)
                Image(systemName: "mappin")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(selected ? Color.white : DriveTheme.blue)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(place.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let distance = model.distanceText(to: place) {
                Text(distance)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56, alignment: .leading)
        .background(selected ? DriveTheme.blue.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
    }

    // MARK: - 전송

    private var sendSection: some View {
        VStack(spacing: 10) {
            if finalStop != nil {
                DriveCard(spacing: 12) {
                    DriveToggleRow(title: "카카오 추천경로로 경유지 자동 등록",
                                   subtitle: "추천경로 중간 지점 최대 2곳을 경유지로 자동 등록해요. 고속도로상 경유지는 기본 5km 전에 전환하며, 가까운 목적지에서는 등록하지 않아요",
                                   isOn: $autoRouteWaypoints)
                    Text("경유지를 넣은 경로가 원래 추천경로보다 3분 또는 5% 이상 늦어지면 그 지점은 버려요. 추천경로가 좋은지 판단하는 게 아니라, 경유지가 반대편 차선이나 옆길에 잘못 찍혀 차가 돌아가게 되는 걸 막기 위한 확인이에요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !waypoints.isEmpty || autoRouteWaypoints {
                DriveCard(spacing: 12) {
                    DriveToggleRow(title: "경유지 자동 전환",
                                   subtitle: autoSwitch
                                       ? "경유지에 가까워지면 다음 목적지를 자동으로 전송해요"
                                       : "끄면 경유지와 최종 목적지를 한 번에 보내고, 도착하면 다음 목적지 안내로 자동 전환해요",
                                   isOn: $autoSwitch)
                    if autoSwitch {
                        DriveHairline()
                        autoSwitchDistanceSlider
                        DriveHairline()
                        highwaySwitchDistanceSection
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: autoSwitch)
            }
            DrivePrimaryButton(title: waypoints.isEmpty ? "목적지 전송"
                                    : (autoSwitch ? "경유지부터 전송" : "경유지·목적지 한 번에 전송"),
                               tint: DriveTheme.blue,
                               enabled: finalStop != nil && !model.isSendingDestination && !planningAutoRoute) {
                guard let finalStop else { return }
                sendWithOptionalAutoRoute(finalStop: finalStop)
            }
            if !model.destinationStatus.isEmpty {
                Text(model.destinationStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 전송 버튼 동작(0.7.157, 0.7.161). 추천경로 자동 등록이 켜져 있으면 카카오 추천경로를 받아
    /// 중간 경유지를 끼워 넣어 추천경로 확인 팝업을 띄운다. 건너뛰는 경우에는 원래 경로 그대로
    /// 보내고, 왜 건너뛰었는지 한 줄 토스트로 알려 준다.
    private func sendWithOptionalAutoRoute(finalStop: StopDraft) {
        let manualWaypoints = waypoints
        guard autoRouteWaypoints else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            return
        }
        guard !model.kakaoKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            showRouteToast("카카오 키가 없어 자동 경유지 없이 보냈어요")
            return
        }
        guard let origin = model.lastPhoneLocation else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            showRouteToast("현재 위치가 없어 자동 경유지 없이 보냈어요")
            return
        }
        // 수동 경유지가 최대 5개면 자동 경유지 자리가 없으므로 API 호출 전에 알리고 보낸다.
        guard manualWaypoints.count < 5 else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            showRouteToast("수동 경유지가 5개라 자동 경유지를 추가하지 못했어요")
            return
        }
        planningAutoRoute = true
        Task { @MainActor in
            let result = await KakaoRecommendedRoutePlanner.plan(
                originLat: origin.coordinate.latitude, originLon: origin.coordinate.longitude,
                manualWaypoints: manualWaypoints, final: finalStop, apiKey: model.kakaoKey)
            planningAutoRoute = false
            switch result {
            case .tooShort:
                model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                purpose: .personal, autoSwitch: autoSwitch,
                                autoSwitchKm: autoSwitchKm)
                showRouteToast("12km 미만이라 자동 경유지 없이 보냈어요")
            case .failed:
                model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                purpose: .personal, autoSwitch: autoSwitch,
                                autoSwitchKm: autoSwitchKm)
                showRouteToast("추천경로 확인에 실패해 원래 목적지로 보냈어요")
            case .planned(let plan):
                guard !plan.insertions.isEmpty else {
                    model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                    purpose: .personal, autoSwitch: autoSwitch,
                                    autoSwitchKm: autoSwitchKm)
                    showRouteToast("추천경로 확인에 실패해 원래 목적지로 보냈어요")
                    return
                }
                // 자동 경유지는 수동 경유지와 합쳐 5개를 넘지 않도록 남은 자리만큼만 넣는다(0.7.161).
                // 수동 경유지가 4개면 자동 경유지는 최대 1개만 들어간다.
                let slots = max(0, 5 - manualWaypoints.count)
                let insertions = Array(plan.insertions.sorted { $0.index < $1.index }.prefix(slots))
                var merged = manualWaypoints
                for item in insertions.sorted(by: { $0.index > $1.index }) {
                    merged.insert(item.stop, at: min(item.index, merged.count))
                }
                merged = Array(merged.prefix(5))
                let autoCount = merged.filter { $0.isAutoRouteWaypoint == true }.count
                guard autoCount > 0 else {
                    model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                    purpose: .personal, autoSwitch: autoSwitch,
                                    autoSwitchKm: autoSwitchKm)
                    showRouteToast("수동 경유지가 5개라 자동 경유지를 추가하지 못했어요")
                    return
                }
                // 바로 보내지 않고 추천경로를 지도 확인 팝업으로 보여 준다(0.7.158, 0.7.161).
                // 고속도로 경유지가 있으면 사용자가 정한 고속도로 전환 거리(기본 5km),
                // 일반 도로면 기존 자동 전환 거리를 적용한다(0.7.162).
                let effectiveSwitchKm = plan.usesHighwayWaypoint
                    ? clampedHighwayAutoSwitchKm : clampedAutoSwitchKm
                pendingRoutePlan = PendingRoutePlan(plan: plan, manualWaypoints: manualWaypoints,
                                                    mergedWaypoints: merged,
                                                    finalStop: finalStop,
                                                    switchKm: effectiveSwitchKm)
            }
        }
    }

    /// 추천경로 자동 등록을 건너뛴 이유를 화면 위쪽 한 줄 토스트로 3초 동안 보여 준다(0.7.161).
    private func showRouteToast(_ text: String) {
        routeToastSeq += 1
        let seq = routeToastSeq
        withAnimation(.easeInOut(duration: 0.18)) { routeToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            guard routeToastSeq == seq else { return }
            withAnimation(.easeInOut(duration: 0.2)) { routeToast = nil }
        }
    }

    @ViewBuilder
    private var routeToastBanner: some View {
        if let routeToast {
            Text(routeToast)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DriveTheme.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(DriveTheme.cardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(DriveTheme.stroke, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// 경유지 자동 전환 거리 슬라이더(2~10km, 1km 간격).
    private var autoSwitchDistanceSlider: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("자동 전환 거리")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Text("\(Int(clampedAutoSwitchKm)) km 전 자동 전환")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(DriveTheme.blue)
            }
            Slider(value: Binding(
                get: { clampedAutoSwitchKm },
                set: { autoSwitchKm = min(max($0.rounded(), 2), 10) }
            ), in: 2...10, step: 1)
            .tint(DriveTheme.blue)
            HStack {
                Text("2 km")
                Spacer(minLength: 0)
                Text("10 km")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DriveTheme.textTertiary)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clampedAutoSwitchKm: Double {
        min(max(autoSwitchKm.rounded(), 2), 10)
    }

    /// 고속도로 경유지 전환 거리 설정 영역을 펼쳤는지. 기본은 접힘(0.7.162).
    @State private var highwaySwitchSettingsExpanded = false
    /// 카카오 추천경로 경유지 자동 등록(0.7.157). 켜면 전송 전에 추천경로 중간 지점을
    /// 경유지로 끼워 넣고 자동 전환으로 보낸다.
    @AppStorage(DriveSettingsKey.autoRouteWaypoints) private var autoRouteWaypoints = false
    @State private var planningAutoRoute = false
    /// 추천경로 확인 팝업에 띄울 추천경로 계획(0.7.158). 확인 후 전송한다.
    @State private var pendingRoutePlan: PendingRoutePlan?
    /// 추천경로 자동 등록을 건너뛴 이유를 한 줄로 알려 주는 토스트(0.7.161).
    @State private var routeToast: String?
    @State private var routeToastSeq = 0
    @State private var addingWaypoint = false
    @State private var showSearchResults = false
    @State private var scrollRequest: String?
    @State private var highlightedWaypointID: UUID?
    /// 현재 최종 목적지를 한 번만 자동으로 채웠는지. 해제하면 다시 채우지 않는다.
    @State private var didPrefillFinalStop = false
    @FocusState private var searchFocused: Bool
    /// 열려 있는 경로 시트의 방향(출근/퇴근). nil이면 닫힘(0.7.150).
    @State private var commuteDirection: CommuteDirection?
    /// 집·회사 버튼 빠른 더블 탭 판정용(0.7.137): 버튼별 마지막 첫 탭 시각과 예약된 원탭 동작.
    @State private var lastTapAt: [StopKind: Date] = [:]
    @State private var pendingTap: [StopKind: DispatchWorkItem] = [:]
    /// 출근 경로 프리셋(기존 키 유지 — 저장된 출근 프리셋 보존).
    @AppStorage("commuteRoutePresetJSON") private var commutePresetJSON = ""
    /// 퇴근 경로 프리셋(0.7.150).
    @AppStorage("commuteRoutePresetHomeJSON") private var commutePresetHomeJSON = ""

    private func commutePreset(for direction: CommuteDirection) -> CommuteRoutePreset? {
        let text = direction == .toWork ? commutePresetJSON : commutePresetHomeJSON
        guard let data = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(CommuteRoutePreset.self, from: data)
    }

    private func saveCommutePreset(_ preset: CommuteRoutePreset, for direction: CommuteDirection) {
        guard let data = try? JSONEncoder().encode(preset),
              let text = String(data: data, encoding: .utf8) else { return }
        if direction == .toWork { commutePresetJSON = text } else { commutePresetHomeJSON = text }
    }

    private func clearCommutePreset(for direction: CommuteDirection) {
        if direction == .toWork { commutePresetJSON = "" } else { commutePresetHomeJSON = "" }
    }

    /// 최하단에 고정 표시하는 경로 요약.
    private var routeSummaryText: String? {
        guard let finalStop else { return nil }
        if waypoints.isEmpty {
            return "목적지: \(finalStop.place.name)"
        }
        var parts = waypoints.enumerated().map { index, stop in
            waypoints.count == 1
                ? "경유지: \(stop.place.name)"
                : "경유지 \(index + 1): \(stop.place.name)"
        }
        parts.append("목적지: \(finalStop.place.name)")
        return parts.joined(separator: " → ")
    }

    private var hasSearchKey: Bool {
        !model.kakaoKey.isEmpty
    }

    private var searchEnabled: Bool {
        !keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && hasSearchKey && !searching
    }

    var body: some View {
        NavigationStack {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 16) {
                        DriveScreenHeader(title: "목적지", subtitle: "검색해서 차량으로 바로 전송해요")
                        if model.hasActiveRoute {
                            activeRouteCard
                        }
                        searchCard
                            .id("search")
                        homeCompanyRow
                        selectedStopBlock
                        waypointCards
                        searchResultsSection
                        sendSection
                        recentSection
                    }
                    .padding(.horizontal, 18)
                    .padding(.top, 8)
                    .padding(.bottom, 30)
                    .animation(.easeInOut(duration: 0.22), value: waypoints.count)
                    .animation(.easeInOut(duration: 0.22), value: finalStop?.id)
                }
                // 핸들을 끌어 경유지 순서를 바꾸는 동안에는 스크롤이 같이 움직이지 않게 막는다(0.7.144).
                .scrollDisabled(draggingWaypointID != nil)
                .scrollDismissesKeyboard(.interactively)
                .onChange(of: scrollRequest) { target in
                    guard let target else { return }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                        withAnimation(.easeInOut(duration: 0.3)) {
                            proxy.scrollTo(target, anchor: .center)
                        }
                        scrollRequest = nil
                    }
                }
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .safeAreaInset(edge: .bottom) { routeSummaryBar }
            .toolbar(.hidden, for: .navigationBar)
            .sheet(item: $commuteDirection) { direction in
                CommuteRouteSheet(
                    direction: direction,
                    preset: commutePreset(for: direction),
                    onSave: { preset in saveCommutePreset(preset, for: direction) },
                    onDelete: { clearCommutePreset(for: direction) },
                    onLoad: { preset in loadCommutePreset(preset, direction: direction, send: false) },
                    onSend: { preset in loadCommutePreset(preset, direction: direction, send: true) }
                )
                .environmentObject(model)
                .presentationDetents([.large])
            }
            .sheet(item: $pendingRoutePlan) { pending in
                RouteCompareSheet(pending: pending,
                                  onSend: {
                    pendingRoutePlan = nil
                    model.sendRoute(waypoints: pending.mergedWaypoints, final: pending.finalStop,
                                    autoSwitch: true,
                                    autoSwitchKm: pending.switchKm)
                },
                                  onSendWithoutAuto: {
                    pendingRoutePlan = nil
                    model.sendRoute(waypoints: pending.manualWaypoints, final: pending.finalStop,
                                    autoSwitch: autoSwitch,
                                    autoSwitchKm: autoSwitchKm)
                },
                                  onCancel: {
                    pendingRoutePlan = nil
                })
                .presentationDetents([.large])
            }
            .onAppear {
                model.startLocationForDestination()
                // 목적지 하나로 주행 중이면 지금 가는 곳을 최종 목적지로 채워 둔다.
                // 경유지만 검색해 추가하고 "경유지부터 전송"을 누르면,
                // 경유지에서 설정한 거리 전에 최종 목적지로 자동 전환된다.
                if !didPrefillFinalStop, finalStop == nil,
                   let current = model.currentFinalStopForWaypoint() {
                    finalStop = current
                    didPrefillFinalStop = true
                }
            }
        }
        .environment(\.colorScheme, .dark)
        .overlay(alignment: .top) {
            routeToastBanner
        }
        .animation(.easeInOut(duration: 0.2), value: routeToast)
    }

    // MARK: - 진행 중 경로

    private var activeRouteCard: some View {
        DriveCard(spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text("진행 중 경로")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
            }
            Text(model.activeRouteText)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
            DrivePrimaryButton(title: model.activeRouteIsBatch ? "다음 목적지로 전환" : "다음 목적지 전송",
                               tint: DriveTheme.blue,
                               enabled: !model.isSendingDestination) {
                model.sendNextStop()
            }
            DriveTextButton(title: "경로 취소", tint: DriveTheme.red) {
                model.cancelRoute()
            }
        }
    }

    // MARK: - 검색

    private var searchCard: some View {
        DriveCard(spacing: 10) {
            if addingWaypoint {
                HStack(spacing: 8) {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 13, weight: .bold))
                    Text("경유지 추가 중 — 검색해서 경유지를 선택하세요")
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(2)
                    Spacer(minLength: 0)
                }
                .foregroundStyle(Color.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(DriveTheme.blue)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .transition(.move(edge: .top).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DriveTheme.textTertiary)
                    TextField(addingWaypoint ? "경유지 검색" : "장소·주소 검색", text: $keyword)
                        .focused($searchFocused)
                        .autocorrectionDisabled()
                        .font(.system(size: 15))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .tint(DriveTheme.blue)
                        .submitLabel(.search)
                        .onSubmit { runSearch() }
                    if !keyword.isEmpty {
                        Button {
                            keyword = ""
                            results = []
                            showSearchResults = false
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 14))
                                .foregroundStyle(DriveTheme.textTertiary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 14)
                .frame(height: 48)
                .background(DriveTheme.field)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                Button {
                    runSearch()
                } label: {
                    Text(searching ? "검색 중" : "검색")
                        .font(.system(size: 14, weight: .bold))
                        .lineLimit(1)
                        .foregroundStyle(searchEnabled ? Color.white : DriveTheme.textTertiary)
                        .padding(.horizontal, 14)
                        .frame(height: 48)
                        .background(searchEnabled ? DriveTheme.blue : DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(!searchEnabled)
            }
            if !hasSearchKey {
                Text("설정에서 카카오 REST 키를 먼저 넣어 주세요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
            if waypoints.count < 5 {
                Button {
                    toggleAddingWaypoint()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: addingWaypoint ? "xmark.circle.fill" : "plus.circle.fill")
                            .font(.system(size: 13, weight: .bold))
                        Text(addingWaypoint ? "경유지 추가 취소" : "경유지 추가 (최대 5개)")
                            .font(.system(size: 13, weight: .bold))
                    }
                    // 기본 상태는 "목적지 전송" 버튼과 같은 파란색 배경 + 흰색 글씨(0.7.115).
                    // 경유지 추가 중(취소)에는 카드 배경에 테두리로 구분한다.
                    .foregroundStyle(Color.white)
                    .frame(maxWidth: .infinity, minHeight: 42)
                    .background(addingWaypoint ? DriveTheme.cardRaised : DriveTheme.blue)
                    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(addingWaypoint ? DriveTheme.stroke : Color.clear, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func runSearch() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, hasSearchKey, !searching else { return }
        searchFocused = false
        searching = true
        Task {
            let found = await model.searchPlaces(keyword: trimmed)
            results = found
            searching = false
            showSearchResults = !found.isEmpty
            if !found.isEmpty {
                scrollRequest = "results"
            }
        }
    }

    // MARK: - 집/회사

    private var homeCompanyRow: some View {
        HStack(spacing: 10) {
            homeCompanyCard(title: "집", icon: .home, kind: .home, enabled: model.homePlace != nil)
            homeCompanyCard(title: "회사", icon: .company, kind: .company,
                            enabled: model.companyPlace != nil)
        }
    }

    /// 글씨 없이 아이콘만 카드 중앙에 놓는다(높이 72pt · 아이콘 50pt).
    /// 미설정이면 비활성·투명도 유지, 접근성 라벨은 "집"/"회사".
    private func homeCompanyCard(title: String, icon: DestinationIcon,
                                 kind: StopKind, enabled: Bool) -> some View {
        let selected = finalStop?.kind == kind
        let card = DestinationIconView(icon: icon, size: 50)
            .frame(maxWidth: .infinity)
            .frame(height: 72)
            // 선택된 집/회사는 눌린 상태임을 알 수 있게 파란 배경·테두리로 표시한다(0.7.115).
            .background(selected ? DriveTheme.blue.opacity(0.22) : DriveTheme.card)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(selected ? DriveTheme.blue : Color.clear, lineWidth: 2)
            )
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .opacity(enabled ? 1 : 0.45)
            .accessibilityLabel(title)
        // 집·회사 모두: 한 번 누르면 선택, 0.22초 안에 빠르게 두 번 누르면 해당 방향 경로 시트
        // (회사=출근 0.7.137, 집=퇴근 0.7.150).
        // SwiftUI 기본 onTapGesture(count: 2)는 판정 대기(약 0.35초)가 길어 원탭이 굼뜨므로
        // 탭 시각과 DispatchWorkItem으로 0.22초 창을 직접 판정한다.
        let direction: CommuteDirection = kind == .company ? .toWork : .toHome
        return AnyView(card
            .onTapGesture { handleHomeCompanyTap(kind: kind, enabled: enabled) }
            .accessibilityHint(direction.doubleTapHint))
    }

    /// 집·회사 버튼 탭 처리: 같은 버튼에 0.22초 안에 두 번째 탭이 오면 예약된 원탭(선택)을 취소하고
    /// 바로 해당 방향 경로 시트를 연다(0.7.137 / 0.7.150). 버튼별로 상태를 따로 둬서
    /// 회사 → 집처럼 다른 버튼을 빠르게 눌러도 시트가 잘못 열리지 않는다.
    private func handleHomeCompanyTap(kind: StopKind, enabled: Bool) {
        guard enabled else { return }
        let now = Date()
        if let last = lastTapAt[kind], now.timeIntervalSince(last) <= 0.22 {
            lastTapAt[kind] = nil
            pendingTap[kind]?.cancel()
            pendingTap[kind] = nil
            commuteDirection = kind == .company ? .toWork : .toHome
            return
        }
        lastTapAt[kind] = now
        pendingTap[kind]?.cancel()
        let work = DispatchWorkItem {
            // 더블 탭으로 이미 처리됐으면 예약된 원탭은 실행하지 않는다.
            guard lastTapAt[kind] != nil else { return }
            pendingTap[kind] = nil
            lastTapAt[kind] = nil
            selectHomeCompany(kind: kind)
        }
        pendingTap[kind] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.22, execute: work)
    }

    /// 출근/퇴근 프리셋을 목적지 화면에 불러오고, send면 바로 전송한다.
    /// 최종 목적지는 방향에 따라 회사/집, 자동 전환 켜짐, 전환 거리는 프리셋에 저장된 1~5km 값(0.7.154).
    private func loadCommutePreset(_ preset: CommuteRoutePreset, direction: CommuteDirection, send: Bool) {
        let place = direction == .toWork ? model.companyPlace : model.homePlace
        guard let place else { return }
        let final = StopDraft(place: place, kind: direction.kind)
        let km = CommuteRoutePreset.clampAutoSwitchKm(preset.autoSwitchKm)
        withAnimation(.easeInOut(duration: 0.25)) {
            finalStop = final
            waypoints = preset.waypoints
            autoSwitch = true
            autoSwitchKm = km
            addingWaypoint = false
            showSearchResults = false
        }
        searchFocused = false
        if send {
            model.sendRoute(waypoints: preset.waypoints, final: final,
                            autoSwitch: true,
                            autoSwitchKm: km)
        }
    }

    // MARK: - 선택한 목적지

    @ViewBuilder
    private var selectedStopBlock: some View {
        if let stop = finalStop {
            destinationSummary(stop)
        }
    }

    private func destinationSummary(_ stop: StopDraft) -> some View {
        DriveCard(spacing: 6) {
            HStack(spacing: 8) {
                Image(systemName: kindIcon(stop.kind))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text(kindTitle(stop.kind))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Button("해제") {
                    didPrefillFinalStop = true
                    withAnimation(.easeInOut(duration: 0.2)) { finalStop = nil }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DriveTheme.textTertiary)
                .buttonStyle(.plain)
            }
            Text(stop.place.name)
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(2)
            Text(stop.place.subtitle)
                .font(.system(size: 13))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(2)
        }
    }

    private func kindIcon(_ kind: StopKind) -> String {
        switch kind {
        case .home: return "house.fill"
        case .company: return "building.2.fill"
        case .place: return "mappin"
        }
    }

    private func kindTitle(_ kind: StopKind) -> String {
        switch kind {
        case .home: return "집"
        case .company: return "회사"
        case .place: return "목적지"
        }
    }

    // MARK: - 경유지

    @ViewBuilder
    private var waypointCards: some View {
        // 0.7.144: '위로' 버튼 대신 오른쪽 드래그 핸들(≡)을 끌어 경유지 순서를 자유롭게 바꾼다.
        // 끄는 동안에는 카드를 손가락에 띄워 따라오게 하고(offset), 놓을 때 화면 좌표로
        // 새 순서를 계산해 waypoints 배열을 바꾼다. 배열 순서와 '경유지 1·2…' 번호가 바로 반영된다.
        VStack(spacing: 16) {
            ForEach(Array(waypoints.enumerated()), id: \.element.id) { index, stop in
                waypointCard(stop, index: index)
                    .background(
                        GeometryReader { proxy in
                            Color.clear.preference(
                                key: WaypointCardFrameKey.self,
                                value: [stop.id: proxy.frame(in: .named(Self.waypointDragSpace))])
                        }
                    )
                    .offset(y: draggingWaypointID == stop.id ? draggingWaypointTranslation : 0)
                    .scaleEffect(draggingWaypointID == stop.id ? 1.02 : 1)
                    .shadow(color: Color.black.opacity(draggingWaypointID == stop.id ? 0.45 : 0),
                            radius: draggingWaypointID == stop.id ? 14 : 0, y: 8)
                    .zIndex(draggingWaypointID == stop.id ? 2 : 0)
                    .opacity(draggingWaypointID == stop.id ? 0.96 : 1)
                    .animation(.easeInOut(duration: 0.16), value: draggingWaypointID)
                    .id("waypoint-\(stop.id.uuidString)")
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .coordinateSpace(name: Self.waypointDragSpace)
        .onPreferenceChange(WaypointCardFrameKey.self) { frames in
            waypointFrames = frames
        }
    }

    private func waypointCard(_ stop: StopDraft, index: Int) -> some View {
        DriveCard(spacing: 8) {
            HStack(spacing: 8) {
                Text("경유지 \(index + 1)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.green)
                Spacer(minLength: 8)
                Image(systemName: "line.3.horizontal")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(draggingWaypointID == stop.id ? DriveTheme.blue : DriveTheme.textSecondary)
                    .frame(width: 40, height: 32)
                    .contentShape(Rectangle())
                    .highPriorityGesture(waypointDragGesture(for: stop))
                    .accessibilityLabel("경유지 \(index + 1) 순서 바꾸기")
                    .accessibilityHint("끌어서 경유지 순서를 바꿉니다")
                Button("삭제") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        waypoints.removeAll { $0.id == stop.id }
                    }
                }
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(DriveTheme.red)
                .buttonStyle(.plain)
            }
            Text(stop.place.name)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
                .lineLimit(2)
            Text(stop.place.subtitle)
                .font(.system(size: 12))
                .foregroundStyle(DriveTheme.textSecondary)
                .lineLimit(2)
        }
        .overlay(
            RoundedRectangle(cornerRadius: DriveTheme.radius, style: .continuous)
                .stroke(DriveTheme.blue, lineWidth: highlightedWaypointID == stop.id ? 2 : 0)
        )
    }

        /// 드래그 핸들의 순서 변경 제스처. 카드 높이가 달라도
    /// 각 카드 중심(midY)과 손가락 위치를 비교해 놓을 위치를 정한다.
    private func waypointDragGesture(for stop: StopDraft) -> some Gesture {
        DragGesture(minimumDistance: 1, coordinateSpace: .named(Self.waypointDragSpace))
            .onChanged { value in
                if draggingWaypointID != stop.id {
                    guard draggingWaypointID == nil else { return }
                    draggingWaypointID = stop.id
                    dragStartFrames = waypointFrames
                    draggingWaypointTranslation = 0
                }
                draggingWaypointTranslation = value.translation.height
            }
            .onEnded { value in
                guard draggingWaypointID == stop.id else { return }
                let frames = dragStartFrames
                let targetY = value.location.y
                let fromIndex = waypoints.firstIndex(where: { $0.id == stop.id }) ?? 0
                let targetIndex = waypoints.reduce(0) { count, other in
                    guard other.id != stop.id, let frame = frames[other.id] else { return count }
                    return count + (frame.midY < targetY ? 1 : 0)
                }
                let clampedTarget = min(max(targetIndex, 0), max(waypoints.count - 1, 0))
                withAnimation(.easeInOut(duration: 0.2)) {
                    if clampedTarget != fromIndex, fromIndex < waypoints.count {
                        let moved = waypoints.remove(at: fromIndex)
                        waypoints.insert(moved, at: clampedTarget)
                    }
                    draggingWaypointID = nil
                    draggingWaypointTranslation = 0
                }
            }
    }

    // MARK: - 검색 결과

    /// 검색 결과 한 행 높이 56 + 구분선 1. 최대 5행까지만 보인다.
    private var searchResultsListHeight: CGFloat {
        let visible = min(results.count, 5)
        return CGFloat(visible * 56 + max(visible - 1, 0))
    }

    @ViewBuilder
    private var searchResultsSection: some View {
        if showSearchResults && !results.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text("검색 결과 \(results.count)")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.textSecondary)
                    Spacer(minLength: 8)
                    Button("접기") {
                        withAnimation(.easeInOut(duration: 0.2)) { showSearchResults = false }
                    }
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .buttonStyle(.plain)
                }
                // 결과는 5개만 보이고 나머지는 목록 안에서 스크롤한다.
                // 새 검색이면 목록을 새로 만들어 스크롤이 맨 위에서 시작한다.
                ScrollView(.vertical, showsIndicators: true) {
                    VStack(spacing: 0) {
                        ForEach(Array(results.enumerated()), id: \.element.id) { index, place in
                            Button {
                                select(place)
                            } label: {
                                searchResultRow(place)
                            }
                            .buttonStyle(.plain)
                            if index < results.count - 1 {
                                Rectangle()
                                    .fill(DriveTheme.stroke)
                                    .frame(height: 1)
                                    .padding(.leading, 60)
                            }
                        }
                    }
                }
                .id(results.map(\.id).joined(separator: "\n"))
                .frame(height: searchResultsListHeight)
                .background(DriveTheme.card)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            }
            .id("results")
        }
    }

    private func searchResultRow(_ place: DestinationPlace) -> some View {
        let selected = finalStop?.place.id == place.id
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(selected ? DriveTheme.blue : DriveTheme.cardRaised)
                Image(systemName: "mappin")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(selected ? Color.white : DriveTheme.blue)
            }
            .frame(width: 36, height: 36)
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name)
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(Color.white)
                    .lineLimit(1)
                Text(place.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(Color.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)
            if let distance = model.distanceText(to: place) {
                Text(distance)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color.white.opacity(0.85))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, minHeight: 56, maxHeight: 56, alignment: .leading)
        .background(selected ? DriveTheme.blue.opacity(0.22) : Color.clear)
        .contentShape(Rectangle())
    }

    // MARK: - 전송

    private var sendSection: some View {
        VStack(spacing: 10) {
            if finalStop != nil {
                DriveCard(spacing: 12) {
                    DriveToggleRow(title: "카카오 추천경로로 경유지 자동 등록",
                                   subtitle: "추천경로 중간 지점 최대 2곳을 경유지로 자동 등록해요. 고속도로상 경유지는 기본 5km 전에 전환하며, 가까운 목적지에서는 등록하지 않아요",
                                   isOn: $autoRouteWaypoints)
                    Text("경유지를 넣은 경로가 원래 추천경로보다 3분 또는 5% 이상 늦어지면 그 지점은 버려요. 추천경로가 좋은지 판단하는 게 아니라, 경유지가 반대편 차선이나 옆길에 잘못 찍혀 차가 돌아가게 되는 걸 막기 위한 확인이에요.")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if !waypoints.isEmpty || autoRouteWaypoints {
                DriveCard(spacing: 12) {
                    DriveToggleRow(title: "경유지 자동 전환",
                                   subtitle: autoSwitch
                                       ? "경유지에 가까워지면 다음 목적지를 자동으로 전송해요"
                                       : "끄면 경유지와 최종 목적지를 한 번에 보내고, 도착하면 다음 목적지 안내로 자동 전환해요",
                                   isOn: $autoSwitch)
                    if autoSwitch {
                        DriveHairline()
                        autoSwitchDistanceSlider
                        DriveHairline()
                        highwaySwitchDistanceSection
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: autoSwitch)
            }
            DrivePrimaryButton(title: waypoints.isEmpty ? "목적지 전송"
                                    : (autoSwitch ? "경유지부터 전송" : "경유지·목적지 한 번에 전송"),
                               tint: DriveTheme.blue,
                               enabled: finalStop != nil && !model.isSendingDestination && !planningAutoRoute) {
                guard let finalStop else { return }
                sendWithOptionalAutoRoute(finalStop: finalStop)
            }
            if !model.destinationStatus.isEmpty {
                Text(model.destinationStatus)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    /// 전송 버튼 동작(0.7.157, 0.7.161). 추천경로 자동 등록이 켜져 있으면 카카오 추천경로를 받아
    /// 중간 경유지를 끼워 넣어 추천경로 확인 팝업을 띄운다. 건너뛰는 경우에는 원래 경로 그대로
    /// 보내고, 왜 건너뛰었는지 한 줄 토스트로 알려 준다.
    private func sendWithOptionalAutoRoute(finalStop: StopDraft) {
        let manualWaypoints = waypoints
        guard autoRouteWaypoints else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            return
        }
        guard !model.kakaoKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            showRouteToast("카카오 키가 없어 자동 경유지 없이 보냈어요")
            return
        }
        guard let origin = model.lastPhoneLocation else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            showRouteToast("현재 위치가 없어 자동 경유지 없이 보냈어요")
            return
        }
        // 수동 경유지가 최대 5개면 자동 경유지 자리가 없으므로 API 호출 전에 알리고 보낸다.
        guard manualWaypoints.count < 5 else {
            model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                            purpose: .personal, autoSwitch: autoSwitch,
                            autoSwitchKm: autoSwitchKm)
            showRouteToast("수동 경유지가 5개라 자동 경유지를 추가하지 못했어요")
            return
        }
        planningAutoRoute = true
        Task { @MainActor in
            let result = await KakaoRecommendedRoutePlanner.plan(
                originLat: origin.coordinate.latitude, originLon: origin.coordinate.longitude,
                manualWaypoints: manualWaypoints, final: finalStop, apiKey: model.kakaoKey)
            planningAutoRoute = false
            switch result {
            case .tooShort:
                model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                purpose: .personal, autoSwitch: autoSwitch,
                                autoSwitchKm: autoSwitchKm)
                showRouteToast("12km 미만이라 자동 경유지 없이 보냈어요")
            case .failed:
                model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                purpose: .personal, autoSwitch: autoSwitch,
                                autoSwitchKm: autoSwitchKm)
                showRouteToast("추천경로 확인에 실패해 원래 목적지로 보냈어요")
            case .planned(let plan):
                guard !plan.insertions.isEmpty else {
                    model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                    purpose: .personal, autoSwitch: autoSwitch,
                                    autoSwitchKm: autoSwitchKm)
                    showRouteToast("추천경로 확인에 실패해 원래 목적지로 보냈어요")
                    return
                }
                // 자동 경유지는 수동 경유지와 합쳐 5개를 넘지 않도록 남은 자리만큼만 넣는다(0.7.161).
                // 수동 경유지가 4개면 자동 경유지는 최대 1개만 들어간다.
                let slots = max(0, 5 - manualWaypoints.count)
                let insertions = Array(plan.insertions.sorted { $0.index < $1.index }.prefix(slots))
                var merged = manualWaypoints
                for item in insertions.sorted(by: { $0.index > $1.index }) {
                    merged.insert(item.stop, at: min(item.index, merged.count))
                }
                merged = Array(merged.prefix(5))
                let autoCount = merged.filter { $0.isAutoRouteWaypoint == true }.count
                guard autoCount > 0 else {
                    model.sendRoute(waypoints: manualWaypoints, final: finalStop,
                                    purpose: .personal, autoSwitch: autoSwitch,
                                    autoSwitchKm: autoSwitchKm)
                    showRouteToast("수동 경유지가 5개라 자동 경유지를 추가하지 못했어요")
                    return
                }
                // 바로 보내지 않고 추천경로를 지도 확인 팝업으로 보여 준다(0.7.158, 0.7.161).
                // 고속도로 경유지가 있으면 사용자가 정한 고속도로 전환 거리(기본 5km),
                // 일반 도로면 기존 자동 전환 거리를 적용한다(0.7.162).
                let effectiveSwitchKm = plan.usesHighwayWaypoint
                    ? clampedHighwayAutoSwitchKm : clampedAutoSwitchKm
                pendingRoutePlan = PendingRoutePlan(plan: plan, manualWaypoints: manualWaypoints,
                                                    mergedWaypoints: merged,
                                                    finalStop: finalStop,
                                                    switchKm: effectiveSwitchKm)
            }
        }
    }

    /// 추천경로 자동 등록을 건너뛴 이유를 화면 위쪽 한 줄 토스트로 3초 동안 보여 준다(0.7.161).
    private func showRouteToast(_ text: String) {
        routeToastSeq += 1
        let seq = routeToastSeq
        withAnimation(.easeInOut(duration: 0.18)) { routeToast = text }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) {
            guard routeToastSeq == seq else { return }
            withAnimation(.easeInOut(duration: 0.2)) { routeToast = nil }
        }
    }

    @ViewBuilder
    private var routeToastBanner: some View {
        if let routeToast {
            Text(routeToast)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(DriveTheme.textPrimary)
                .multilineTextAlignment(.center)
                .lineLimit(2)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(DriveTheme.cardRaised)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(DriveTheme.stroke, lineWidth: 1))
                .shadow(color: Color.black.opacity(0.35), radius: 10, y: 4)
                .padding(.horizontal, 18)
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    /// 경유지 자동 전환 거리 슬라이더(2~10km, 1km 간격).
    private var autoSwitchDistanceSlider: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Text("자동 전환 거리")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Text("\(Int(clampedAutoSwitchKm)) km 전 자동 전환")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(DriveTheme.blue)
            }
            Slider(value: Binding(
                get: { clampedAutoSwitchKm },
                set: { autoSwitchKm = min(max($0.rounded(), 2), 10) }
            ), in: 2...10, step: 1)
            .tint(DriveTheme.blue)
            HStack {
                Text("2 km")
                Spacer(minLength: 0)
                Text("10 km")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DriveTheme.textTertiary)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clampedAutoSwitchKm: Double {
        min(max(autoSwitchKm.rounded(), 2), 10)
    }

    /// 고속도로 경유지 전환 거리 설정(0.7.162). 기본은 접혀 있고, 펼치면 2~10km 슬라이더로 조정한다.
    private var highwaySwitchDistanceSection: some View {
        VStack(spacing: 10) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    highwaySwitchSettingsExpanded.toggle()
                }
            } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("고속도로 경유지 전환 거리")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DriveTheme.textPrimary)
                        Text("고속도로상 경유지는 기본 \(Int(clampedHighwayAutoSwitchKm)) km 전에 자동 전환해요")
                            .font(.system(size: 12))
                            .foregroundStyle(DriveTheme.textSecondary)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 8)
                    Text("\(Int(clampedHighwayAutoSwitchKm)) km")
                        .font(.system(size: 14, weight: .heavy))
                        .foregroundStyle(DriveTheme.blue)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.textTertiary)
                        .rotationEffect(.degrees(highwaySwitchSettingsExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("고속도로 경유지 전환 거리 설정")

            if highwaySwitchSettingsExpanded {
                VStack(spacing: 6) {
                    HStack(spacing: 8) {
                        Text("고속도로 경유지 전환 거리")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(DriveTheme.textSecondary)
                        Spacer(minLength: 8)
                        Text("\(Int(clampedHighwayAutoSwitchKm)) km 전 자동 전환")
                            .font(.system(size: 14, weight: .heavy))
                            .foregroundStyle(DriveTheme.blue)
                    }
                    Slider(value: Binding(
                        get: { clampedHighwayAutoSwitchKm },
                        set: { highwayWaypointAutoSwitchKm = min(max($0.rounded(), 2), 10) }
                    ), in: 2...10, step: 1)
                    .tint(DriveTheme.blue)
                    HStack {
                        Text("2 km")
                        Spacer(minLength: 0)
                        Text("10 km")
                    }
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(DriveTheme.textTertiary)
                }
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var clampedHighwayAutoSwitchKm: Double {
        min(max(highwayWaypointAutoSwitchKm.rounded(), 2), 10)
    }


    // MARK: - 최근 전송

    private var recentSection: some View {
        DriveCard(spacing: 10) {
            HStack(spacing: 8) {
                Text("최근 전송")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
            }
            if model.recentSendRecords.isEmpty {
                Text("아직 전송 기록이 없습니다")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            } else {
                // 5개 높이만 보여주고 나머지는 접기 없이 스크롤한다.
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(model.recentSendRecords) { record in
                            HStack(alignment: .top, spacing: 8) {
                                Button {
                                    reuse(record)
                                } label: {
                                    VStack(alignment: .leading, spacing: 3) {
                                        HStack(spacing: 8) {
                                            Text(record.placeName)
                                                .font(.system(size: 14, weight: .semibold))
                                                .foregroundStyle(DriveTheme.textPrimary)
                                                .lineLimit(1)
                                            Spacer(minLength: 0)
                                            Text(record.sentAt, format: .dateTime.month().day().hour().minute())
                                                .font(.system(size: 11))
                                                .foregroundStyle(DriveTheme.textTertiary)
                                        }
                                        if !recentDetail(record).isEmpty {
                                            Text(recentDetail(record))
                                                .font(.system(size: 11))
                                                .foregroundStyle(DriveTheme.textSecondary)
                                                .lineLimit(1)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                Button {
                                    model.deleteSendRecord(id: record.id)
                                } label: {
                                    Image(systemName: "trash")
                                        .font(.system(size: 12))
                                        .foregroundStyle(DriveTheme.textTertiary)
                                }
                                .buttonStyle(.plain)
                            }
                            .frame(height: 44)
                            DriveHairline()
                        }
                    }
                }
                .frame(height: CGFloat(min(model.recentSendRecords.count, 5)) * 45)
                .scrollIndicators(.visible)
            }
        }
    }

    /// 최근 전송 줄의 부가 정보. 경유지였을 때만 `경유지 1/2` 같은 순서를 보여 준다.
    private func recentDetail(_ record: SendRecord) -> String {
        record.isWaypoint ? "경유지 \(record.stopIndex + 1)/\(record.stopCount)" : ""
    }

    // MARK: - 하단 고정 경로 요약

    @ViewBuilder
    private var routeSummaryBar: some View {
        if let routeSummaryText {
            HStack(spacing: 8) {
                // 최하단 목적지 요약 바는 "목적지 전송" 버튼(17pt)보다 20% 크게: 17 × 1.2 = 20.4 → 21pt(0.7.115).
                Image(systemName: "arrow.triangle.turn.up.right.diamond.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DriveTheme.blue)
                Text(routeSummaryText)
                    .font(.system(size: 21, weight: .heavy))
                    .foregroundStyle(DriveTheme.textPrimary)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(DriveTheme.cardRaised)
            .overlay(alignment: .top) {
                Rectangle().fill(DriveTheme.stroke).frame(height: 1)
            }
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    // MARK: - 선택 동작

    private func toggleAddingWaypoint() {
        withAnimation(.easeInOut(duration: 0.25)) {
            addingWaypoint.toggle()
            if addingWaypoint {
                keyword = ""
                results = []
                showSearchResults = false
            }
        }
        if addingWaypoint {
            scrollRequest = "search"
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                searchFocused = true
            }
        } else {
            searchFocused = false
        }
    }

    private func select(_ place: DestinationPlace) {
        // 기본은 개인용(업무용 토글 꺼짐). 업무용일 때만 카드에서 켠다.
        let stop = StopDraft(place: place, kind: .place, isClient: false,
                             clientName: place.name, isBusiness: false)
        if addingWaypoint {
            guard waypoints.count < 5 else { return }
            withAnimation(.easeInOut(duration: 0.25)) {
                waypoints.append(stop)
                addingWaypoint = false
                showSearchResults = false
                highlightedWaypointID = stop.id
            }
            searchFocused = false
            scrollRequest = "waypoint-\(stop.id.uuidString)"
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) {
                if highlightedWaypointID == stop.id {
                    withAnimation { highlightedWaypointID = nil }
                }
            }
        } else {
            withAnimation(.easeInOut(duration: 0.25)) {
                finalStop = stop
                showSearchResults = false
            }
            searchFocused = false
        }
    }

    private func selectHomeCompany(kind: StopKind) {
        let place = kind == .home ? model.homePlace : model.companyPlace
        guard let place else { return }
        withAnimation(.easeInOut(duration: 0.25)) {
            finalStop = StopDraft(place: place, kind: kind, isClient: false,
                                  clientName: "", isBusiness: false)
            showSearchResults = false
        }
        searchFocused = false
    }

    private func reuse(_ record: SendRecord) {
        withAnimation(.easeInOut(duration: 0.25)) {
            finalStop = StopDraft(place: record.place, kind: record.kind,
                                  isClient: false, clientName: "", isBusiness: false)
            showSearchResults = false
        }
    }

    private var finalBinding: Binding<StopDraft> {
        Binding(
            get: { finalStop ?? StopDraft(place: DestinationPlace(
                name: "", roadAddress: "", lotAddress: "", latitude: 0, longitude: 0)) },
            set: { finalStop = $0 }
        )
    }

    private func stopBinding(id: UUID) -> Binding<StopDraft> {
        Binding(
            get: { waypoints.first { $0.id == id } ?? StopDraft(place: DestinationPlace(
                name: "", roadAddress: "", lotAddress: "", latitude: 0, longitude: 0)) },
            set: { newValue in
                if let index = waypoints.firstIndex(where: { $0.id == id }) {
                    waypoints[index] = newValue
                }
            }
        )
    }
}

/// 집/회사 설정 입력란. 주소만 넣고 버튼을 누르면 카카오 주소 검색으로 좌표를 채운다.
struct PlaceFieldsView: View {
    @EnvironmentObject var model: AppModel
    let title: String
    @Binding var name: String
    @Binding var address: String
    @Binding var latitude: String
    @Binding var longitude: String
    @State private var converting = false
    @State private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(DriveTheme.textPrimary)
            TextField("\(title) 이름", text: $name)
                .autocorrectionDisabled()
                .driveField()
            TextField("\(title) 주소", text: $address)
                .autocorrectionDisabled()
                .driveField()
            HStack(spacing: 8) {
                TextField("위도", text: $latitude)
                    .keyboardType(.decimalPad)
                    .driveField()
                TextField("경도", text: $longitude)
                    .keyboardType(.decimalPad)
                    .driveField()
            }
            Button {
                converting = true
                message = ""
                Task {
                    if let place = await model.geocodeAddress(address) {
                        latitude = String(format: "%.6f", place.latitude)
                        longitude = String(format: "%.6f", place.longitude)
                        if !place.address.isEmpty { address = place.address }
                        message = "좌표를 채웠어요"
                    } else {
                        message = model.destinationStatus
                    }
                    converting = false
                }
            } label: {
                Text(converting ? "좌표 찾는 중" : "주소로 좌표 찾기")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.blue)
                    .frame(maxWidth: .infinity, minHeight: 40, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || model.kakaoKey.isEmpty || converting)
            .opacity(address.trimmingCharacters(in: .whitespaces).isEmpty || model.kakaoKey.isEmpty || converting ? 0.5 : 1)
            if model.kakaoKey.isEmpty {
                Text("카카오 키를 넣으면 주소만으로 좌표를 찾을 수 있어요")
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            } else if !message.isEmpty {
                Text(message)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        }
    }
}

// MARK: - 출근/퇴근 경로 (회사·집 버튼 빠른 더블 탭, 0.7.137 / 0.7.150)

/// 출근·퇴근 때 쓰는 경로를 사전 지정해 저장하고 불러오는 시트.
/// 경유지 최대 두 곳(순서 변경 가능) + 최종 목적지(회사/집) + 1~5km 자동 전환 거리 슬라이더(0.7.154).
struct CommuteRouteSheet: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let direction: CommuteDirection
    let preset: CommuteRoutePreset?
    let onSave: (CommuteRoutePreset) -> Void
    let onDelete: () -> Void
    let onLoad: (CommuteRoutePreset) -> Void
    let onSend: (CommuteRoutePreset) -> Void

    private var destinationPlace: DestinationPlace? {
        direction == .toWork ? model.companyPlace : model.homePlace
    }

    @State private var editing = false
    @State private var keyword = ""
    @State private var results: [DestinationPlace] = []
    @State private var searching = false
    /// 편집 중인 경유지(순서 포함, 최대 2곳) — 0.7.151.
    @State private var waypoints: [StopDraft] = []
    /// 경유지 자동 전환 거리(km) — 1~5km, 0.5km 간격(0.7.154).
    @State private var autoSwitchKm: Double = CommuteRoutePreset.defaultAutoSwitchKm
    /// 경유지가 이미 두 곳일 때 추가를 막고 보여 주는 안내(0.7.151).
    @State private var showLimitHint = false
    @State private var savedPreset: CommuteRoutePreset?
    @FocusState private var searchFocused: Bool

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    DriveScreenHeader(title: direction.title,
                                      subtitle: direction.subtitle)
                    if let preset = savedPreset, !editing {
                        savedCard(preset)
                    } else {
                        editCard
                    }
                }
                .padding(.horizontal, 18)
                .padding(.top, 8)
                .padding(.bottom, 30)
            }
            .background(DriveTheme.background.ignoresSafeArea())
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("닫기") { dismiss() }
                }
            }
            .onAppear {
                savedPreset = preset
                autoSwitchKm = preset?.autoSwitchKm ?? CommuteRoutePreset.defaultAutoSwitchKm
                if preset == nil { editing = true }
            }
        }
        .environment(\.colorScheme, .dark)
    }

    private func savedCard(_ preset: CommuteRoutePreset) -> some View {
        VStack(spacing: 10) {
            DriveCard(spacing: 8) {
                ForEach(Array(preset.waypoints.enumerated()), id: \.element.id) { index, stop in
                    Text(preset.waypoints.count > 1 ? "경유지 \(index + 1)" : "경유지")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.green)
                    Text(stop.place.name)
                        .font(.system(size: 20, weight: .heavy))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .lineLimit(2)
                    Text(stop.place.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(DriveTheme.textSecondary)
                        .lineLimit(2)
                    if index < preset.waypoints.count - 1 {
                        DriveHairline()
                    }
                }
                DriveHairline()
                HStack(spacing: 8) {
                    Image(systemName: direction.finalIcon)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.blue)
                    Text(direction.finalLabel)
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Spacer(minLength: 8)
                    Text("\(TripPurpose.personal.label) · \(AppModel.kmText(preset.autoSwitchKm * 1000)) 전 자동 전환")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
            }
            DrivePrimaryButton(title: direction.sendButtonTitle,
                               tint: DriveTheme.blue,
                               enabled: destinationPlace != nil && !model.isSendingDestination) {
                onSend(preset)
                dismiss()
            }
            DrivePrimaryButton(title: "불러오기만",
                               tint: DriveTheme.cardRaised,
                               enabled: destinationPlace != nil) {
                onLoad(preset)
                dismiss()
            }
            HStack(spacing: 16) {
                DriveTextButton(title: "경유지 수정", tint: DriveTheme.blue) {
                    waypoints = preset.waypoints
                    autoSwitchKm = CommuteRoutePreset.clampAutoSwitchKm(preset.autoSwitchKm)
                    showLimitHint = false
                    editing = true
                }
                DriveTextButton(title: "삭제", tint: DriveTheme.red) {
                    savedPreset = nil
                    onDelete()
                    waypoints = []
                    autoSwitchKm = CommuteRoutePreset.defaultAutoSwitchKm
                    showLimitHint = false
                    editing = true
                }
            }
            if destinationPlace == nil {
                Text(direction.missingAddressHint)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textTertiary)
            }
        }
    }

    private var editCard: some View {
        VStack(spacing: 10) {
            DriveCard(spacing: 10) {
                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DriveTheme.textTertiary)
                        TextField(direction.searchPlaceholder, text: $keyword)
                            .focused($searchFocused)
                            .autocorrectionDisabled()
                            .font(.system(size: 15))
                            .foregroundStyle(DriveTheme.textPrimary)
                            .tint(DriveTheme.blue)
                            .submitLabel(.search)
                            .onSubmit { runSearch() }
                    }
                    .padding(.horizontal, 14)
                    .frame(height: 48)
                    .background(DriveTheme.field)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    Button {
                        runSearch()
                    } label: {
                        Text(searching ? "검색 중" : "검색")
                            .font(.system(size: 14, weight: .bold))
                            .foregroundStyle(Color.white)
                            .padding(.horizontal, 14)
                            .frame(height: 48)
                            .background(DriveTheme.blue)
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(keyword.trimmingCharacters(in: .whitespaces).isEmpty
                              || model.kakaoKey.isEmpty || searching)
                }
                if model.kakaoKey.isEmpty {
                    Text("설정에서 카카오 REST 키를 먼저 넣어 주세요")
                        .font(.system(size: 12))
                        .foregroundStyle(DriveTheme.textTertiary)
                }
                if waypoints.count >= CommuteRoutePreset.maxWaypoints {
                    Text("경유지는 최대 두 곳까지 넣을 수 있어요. 다른 곳을 넣으려면 하나를 먼저 빼 주세요.")
                        .font(.system(size: 12, weight: showLimitHint ? .bold : .regular))
                        .foregroundStyle(showLimitHint ? DriveTheme.orange : DriveTheme.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                ForEach(results) { place in
                    Button {
                        addWaypoint(place)
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(place.name)
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(DriveTheme.textPrimary)
                                .lineLimit(1)
                            Text(place.subtitle)
                                .font(.system(size: 12))
                                .foregroundStyle(DriveTheme.textSecondary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    DriveHairline()
                }
            }
            if !waypoints.isEmpty {
                DriveCard(spacing: 10) {
                    HStack(spacing: 8) {
                        Text("선택한 경유지")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(DriveTheme.green)
                        Spacer(minLength: 8)
                        Text("\(waypoints.count)/\(CommuteRoutePreset.maxWaypoints)")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DriveTheme.textTertiary)
                    }
                    ForEach(Array(waypoints.enumerated()), id: \.element.id) { index, stop in
                        waypointRow(stop, index: index)
                        if index < waypoints.count - 1 {
                            DriveHairline()
                        }
                    }
                }
                autoSwitchDistanceCard
                DrivePrimaryButton(title: direction.saveButtonTitle,
                                   tint: DriveTheme.blue,
                                   enabled: !waypoints.isEmpty) {
                    let newPreset = CommuteRoutePreset(waypoints: waypoints,
                                                       autoSwitchKm: clampedAutoSwitchKm)
                    savedPreset = newPreset
                    onSave(newPreset)
                    showLimitHint = false
                    editing = false
                }
            }
            if savedPreset != nil {
                DriveTextButton(title: "수정 취소", tint: DriveTheme.textSecondary) {
                    editing = false
                }
            }
        }
    }

    /// 경유지 자동 전환 거리 슬라이더(1~5km, 0.5km 간격). 목적지 화면의 슬라이더와 같은 스타일이다(0.7.154).
    private var autoSwitchDistanceCard: some View {
        DriveCard(spacing: 8) {
            HStack(spacing: 8) {
                Text("경유지 자동 전환 거리")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DriveTheme.textSecondary)
                Spacer(minLength: 8)
                Text("\(AppModel.kmText(clampedAutoSwitchKm * 1000)) 전 자동 전환")
                    .font(.system(size: 14, weight: .heavy))
                    .foregroundStyle(DriveTheme.blue)
            }
            Slider(value: Binding(
                get: { clampedAutoSwitchKm },
                set: { autoSwitchKm = CommuteRoutePreset.clampAutoSwitchKm($0) }
            ), in: CommuteRoutePreset.autoSwitchKmRange, step: 0.5)
            .tint(DriveTheme.blue)
            HStack {
                Text("1 km")
                Spacer(minLength: 0)
                Text("5 km")
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(DriveTheme.textTertiary)
        }
    }

    private var clampedAutoSwitchKm: Double {
        CommuteRoutePreset.clampAutoSwitchKm(autoSwitchKm)
    }

    /// 선택한 경유지 한 행: 번호·이름·주소와 위/아래 순서 변경(끝에서는 비활성)·빼기 버튼(0.7.151).
    private func waypointRow(_ stop: StopDraft, index: Int) -> some View {
        let isFirst = index == 0
        let isLast = index == waypoints.count - 1
        return HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                Text("경유지 \(index + 1)")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(DriveTheme.green)
                Text(stop.place.name)
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(DriveTheme.textPrimary)
                    .lineLimit(2)
                Text(stop.place.subtitle)
                    .font(.system(size: 12))
                    .foregroundStyle(DriveTheme.textSecondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 8)
            HStack(spacing: 4) {
                Button {
                    moveWaypoint(at: index, by: -1)
                } label: {
                    Image(systemName: "chevron.up")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isFirst)
                .opacity(isFirst ? 0.3 : 1)
                .accessibilityLabel("경유지 \(index + 1) 위로")
                Button {
                    moveWaypoint(at: index, by: 1)
                } label: {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                        .frame(width: 34, height: 34)
                        .background(DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(isLast)
                .opacity(isLast ? 0.3 : 1)
                .accessibilityLabel("경유지 \(index + 1) 아래로")
                Button {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        waypoints.removeAll { $0.id == stop.id }
                    }
                    showLimitHint = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(DriveTheme.red)
                        .frame(width: 34, height: 34)
                        .background(DriveTheme.cardRaised)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("경유지 \(index + 1) 빼기")
            }
        }
    }

    /// 검색 결과를 경유지에 추가한다. 이미 두 곳이면 추가하지 않고 안내를 띄운다(0.7.151).
    private func addWaypoint(_ place: DestinationPlace) {
        guard waypoints.count < CommuteRoutePreset.maxWaypoints else {
            showLimitHint = true
            return
        }
        let stop = StopDraft(place: place, kind: .place,
                             isClient: false, clientName: "",
                             isBusiness: false)
        withAnimation(.easeInOut(duration: 0.2)) {
            waypoints.append(stop)
        }
        showLimitHint = false
        results = []
        searchFocused = false
    }

    private func moveWaypoint(at index: Int, by delta: Int) {
        let target = index + delta
        guard waypoints.indices.contains(index), waypoints.indices.contains(target) else { return }
        withAnimation(.easeInOut(duration: 0.2)) {
            waypoints.swapAt(index, target)
        }
    }

    private func runSearch() {
        let trimmed = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !model.kakaoKey.isEmpty, !searching else { return }
        searchFocused = false
        searching = true
        Task {
            results = await model.searchPlaces(keyword: trimmed)
            searching = false
        }
    }
}

// MARK: - 카카오 추천경로 경유지 자동 등록 

/// 카카오내비 추천경로(RECOMMEND)를 받아 중간 지점 1~2곳을 경유지로 자동 등록한다.
/// 차가 최종 목적지만 보고 원치 않는 경로로 가는 것을 막으려는 선택 옵션이다.
/// 부작용 방지 규칙:
/// - 전체 경로가 12km 미만이면 등록하지 않는다(가까운 목적지에서는 경유지가 방해).
/// - 분기점·출구·교차로 등 안내 지점 800m 안쪽은 피하고, 직선 구간(전후 300m 방위 변화
///   작음)과 같은 도로명이 이어지는 구간을 우선한다.
/// - 고속도로 구간 지점이 있으면 자동 전환 거리 기본값을 5km로 넉넉히 잡는다.
/// - 경유지를 넣은 경로의 도착 시간(소요시간)이 원래 추천경로보다 일정 이상
///   (3분 또는 5% 중 큰 값) 늦어지면 그 지점 조합을 버리고, 지점 1곳만으로 다시
///   검증한다. 거리 기준이 아니라 시간 기준이라, 막혀서 돌아가는 추천경로는 그대로 살린다.
/// 검증까지 실패하면 자동 경유지 없이 원래 목적지만 보낸다(전송 자체는 막지 않는다).
enum KakaoRecommendedRoutePlanner {
    struct Plan {
        /// 수동 경유지 배열에 끼워 넣을 자동 경유지(삽입 위치, 정차지).
        var insertions: [(index: Int, stop: StopDraft)]
        /// 권장 자동 전환 거리(km). 고속도로 경유지가 있으면 5km, 일반 도로면 2km.
        var switchKm: Double
        /// 자동 경유지가 고속도로(자동차전용도로 포함) 위에 있는지.
        /// true면 전송 시 사용자가 정한 고속도로 경유지 전환 거리를 적용한다.
        var usesHighwayWaypoint: Bool = false
        var note: String
        /// 지도 확인 팝업용: 자동 경유지를 넣은 추천경로의 경로선·거리·소요시간.
        var recommendedPoints: [CLLocationCoordinate2D] = []
        var recommendedDistanceM: Double = 0
        var recommendedDurationSec: Double = 0
        /// 지도 비교 팝업용: 자동 경유지를 넣기 전 원래 추천경로의 경로선·거리·소요시간.
        var originalPoints: [CLLocationCoordinate2D] = []
        var originalDistanceM: Double = 0
        var originalDurationSec: Double = 0
    }

    /// plan() 결과. 건너뛴 이유를 호출 쪽 토스트로 보여 주기 위해 성공·12km 미만·실패를 나눈다.
    enum PlanResult {
        case planned(Plan)
        /// 전체 경로가 12km 미만이라 자동 경유지를 등록하지 않는다.
        case tooShort
        /// 길찾기 실패 또는 자동 경유지 경로의 시간 검증 실패.
        case failed
    }

    private struct RouteData {
        var distanceM: Double
        var durationSec: Double
        /// 경로선 점과 누적 거리(m).
        var points: [(lat: Double, lon: Double, alongM: Double)]
        /// 도로 구간(이름, 시작·끝 누적 거리).
        var roads: [(name: String, startM: Double, endM: Double)]
        /// 안내 지점 누적 거리(분기·출구·회전 등). 근처는 후보에서 제외한다.
        var guideAlongM: [Double]
        /// 구간 경계 누적 거리(수동 경유지 위치). 근처도 제외한다.
        var sectionBoundsM: [Double]
    }

    private static let minRouteM: Double = 12_000
    private static let twoPointRouteM: Double = 30_000
    private static let guideAvoidM: Double = 800
    private static let endAvoidM: Double = 3_000
    /// 고속도로 경유지로 볼 도로 이름 키워드.
    private static let highwayRoadKeywords = [
        "고속도로", "자동차전용", "순환", "올림픽대로", "강변북로", "자유로", "간선도로"
    ]

    /// 현재 위치에서 최종 목적지까지(수동 경유지 경유) 추천경로를 받아 자동 경유지를 고른다.
    /// 실패·부적합하면 이유를 담은 PlanResult를 돌려주고, 호출 쪽은 원래 경로 그대로 전송한다.
    static func plan(originLat: Double, originLon: Double,
                     manualWaypoints: [StopDraft], final: StopDraft,
                     apiKey: String) async -> PlanResult {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return .failed }
        let manualPlaces = manualWaypoints.map(\.place)
        guard let base = await fetch(originLat: originLat, originLon: originLon,
                                     waypoints: manualPlaces, final: final.place, apiKey: key)
        else { return .failed }
        guard base.distanceM >= minRouteM else { return .tooShort }

        let wanted = base.distanceM >= twoPointRouteM ? 2 : 1
        // 후보 위치 비율 조합을 순서대로 시도한다. 시간 검증에 걸리면 다음 조합으로 넘어간다.
        let fractionSets: [[Double]] = wanted == 2
            ? [[1.0 / 3.0, 2.0 / 3.0], [0.25, 0.6], [0.4, 0.75], [0.5]]
            : [[0.5], [0.4], [0.6]]
        let timeBudget = max(180.0, base.durationSec * 0.05)

        for fractions in fractionSets {
            var chosen: [(alongM: Double, lat: Double, lon: Double, road: String)] = []
            var ok = true
            for fraction in fractions {
                guard let candidate = pickCandidate(in: base, targetM: base.distanceM * fraction,
                                                    excluding: chosen.map(\.alongM)) else {
                    ok = false; break
                }
                chosen.append(candidate)
            }
            guard ok, !chosen.isEmpty else { continue }
            chosen.sort { $0.alongM < $1.alongM }

            // 자동 경유지를 끼운 전체 순서로 다시 길찾기를 받아 시간 증가를 검증한다.
            let merged = mergedPlaces(manual: manualWaypoints, auto: chosen, base: base)
            guard let check = await fetch(originLat: originLat, originLon: originLon,
                                          waypoints: merged.places, final: final.place, apiKey: key)
            else { continue }
            guard check.durationSec <= base.durationSec + timeBudget else { continue }

            let onHighway = chosen.contains { item in
                Self.highwayRoadKeywords.contains { item.road.contains($0) }
            }
            let insertions = merged.insertions.enumerated().map { offset, item -> (index: Int, stop: StopDraft) in
                var stop = StopDraft(place: DestinationPlace(
                    name: "추천경로 경유지 \(offset + 1)",
                    roadAddress: item.road, lotAddress: "",
                    latitude: item.lat, longitude: item.lon))
                stop.isAutoRouteWaypoint = true
                return (index: item.index, stop: stop)
            }
            return .planned(Plan(insertions: insertions,
                                 switchKm: onHighway ? 5.0 : 2.0,
                                 usesHighwayWaypoint: onHighway,
                                 note: "카카오 추천경로 경유지 \(insertions.count)곳 자동 등록",
                                 recommendedPoints: check.points.map {
                                     CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
                                 },
                                 recommendedDistanceM: check.distanceM,
                                 recommendedDurationSec: check.durationSec,
                                 originalPoints: base.points.map {
                                     CLLocationCoordinate2D(latitude: $0.lat, longitude: $0.lon)
                                 },
                                 originalDistanceM: base.distanceM,
                                 originalDurationSec: base.durationSec))
        }
        return .failed
    }

    /// 수동 경유지 구간 경계를 기준으로 자동 경유지가 들어갈 삽입 위치를 정한다.
    private static func mergedPlaces(manual: [StopDraft],
                                     auto: [(alongM: Double, lat: Double, lon: Double, road: String)],
                                     base: RouteData)
        -> (places: [DestinationPlace],
            insertions: [(index: Int, lat: Double, lon: Double, road: String)]) {
        // sectionBoundsM[i]는 i번째 수동 경유지까지의 누적 거리다.
        var insertions: [(index: Int, lat: Double, lon: Double, road: String)] = []
        for point in auto {
            var index = manual.count
            for (i, bound) in base.sectionBoundsM.enumerated() where point.alongM < bound {
                index = i; break
            }
            insertions.append((index: index, lat: point.lat, lon: point.lon, road: point.road))
        }
        var places = manual.map(\.place)
        // 뒤쪽 삽입부터 넣어야 앞쪽 인덱스가 밀리지 않는다.
        for item in insertions.sorted(by: { $0.index > $1.index }) {
            places.insert(DestinationPlace(name: "추천경로 경유지", roadAddress: item.road,
                                           lotAddress: "", latitude: item.lat, longitude: item.lon),
                          at: min(item.index, places.count))
        }
        return (places, insertions)
    }

    /// 목표 거리 근처에서 안내 지점을 피하고 직선·같은 도로 구간인 점을 고른다.
    private static func pickCandidate(in route: RouteData, targetM: Double,
                                      excluding: [Double])
        -> (alongM: Double, lat: Double, lon: Double, road: String)? {
        var best: (score: Double, alongM: Double, lat: Double, lon: Double, road: String)?
        for point in route.points {
            let along = point.alongM
            guard along > endAvoidM, along < route.distanceM - endAvoidM else { continue }
            guard abs(along - targetM) < route.distanceM * 0.18 else { continue }
            if route.guideAlongM.contains(where: { abs($0 - along) < guideAvoidM }) { continue }
            if route.sectionBoundsM.contains(where: { abs($0 - along) < endAvoidM }) { continue }
            if excluding.contains(where: { abs($0 - along) < 5_000 }) { continue }
            let road = roadName(in: route, at: along)
            var score = abs(along - targetM)
            // 같은 도로명이 전후 500m 이어지면 가산점(점수 차감).
            if roadName(in: route, at: along - 500) == road,
               roadName(in: route, at: along + 500) == road, !road.isEmpty {
                score -= 1_500
            }
            // 전후 300m 방위 변화가 크면(커브·분기 근처) 감점한다.
            if let before = pointAt(in: route, alongM: along - 300),
               let after = pointAt(in: route, alongM: along + 300) {
                let turn = bearingChange(before: before, mid: (point.lat, point.lon), after: after)
                if turn > 25 { score += 3_000 } else if turn > 12 { score += 1_000 }
            }
            if best == nil || score < best!.score {
                best = (score, along, point.lat, point.lon, road)
            }
        }
        guard let best else { return nil }
        return (best.alongM, best.lat, best.lon, best.road)
    }

    private static func roadName(in route: RouteData, at alongM: Double) -> String {
        route.roads.first { alongM >= $0.startM && alongM <= $0.endM }?.name ?? ""
    }

    private static func pointAt(in route: RouteData, alongM: Double) -> (lat: Double, lon: Double)? {
        route.points.min { abs($0.alongM - alongM) < abs($1.alongM - alongM) }
            .map { ($0.lat, $0.lon) }
    }

    private static func bearingChange(before: (lat: Double, lon: Double),
                                      mid: (lat: Double, lon: Double),
                                      after: (lat: Double, lon: Double)) -> Double {
        func bearing(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double)) -> Double {
            let dLon = (b.lon - a.lon) * .pi / 180
            let lat1 = a.lat * .pi / 180, lat2 = b.lat * .pi / 180
            let y = sin(dLon) * cos(lat2)
            let x = cos(lat1) * sin(lat2) - sin(lat1) * cos(lat2) * cos(dLon)
            return atan2(y, x) * 180 / .pi
        }
        var diff = abs(bearing(mid, after) - bearing(before, mid))
        if diff > 180 { diff = 360 - diff }
        return diff
    }

    private static func fetch(originLat: Double, originLon: Double,
                              waypoints: [DestinationPlace], final: DestinationPlace,
                              apiKey: String) async -> RouteData? {
        var components = URLComponents(string: "https://apis-navi.kakaomobility.com/v1/directions")!
        var items = [
            URLQueryItem(name: "origin", value: "\(originLon),\(originLat)"),
            URLQueryItem(name: "destination", value: "\(final.longitude),\(final.latitude)"),
            URLQueryItem(name: "priority", value: "RECOMMEND"),
            URLQueryItem(name: "summary", value: "false"),
        ]
        if !waypoints.isEmpty {
            items.append(URLQueryItem(
                name: "waypoints",
                value: waypoints.map { "\($0.longitude),\($0.latitude)" }.joined(separator: "|")))
        }
        components.queryItems = items
        guard let url = components.url else { return nil }
        var request = URLRequest(url: url)
        request.setValue("KakaoAK \(apiKey)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 10
        guard let (data, _) = try? await URLSession.shared.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let route = (json["routes"] as? [[String: Any]])?.first,
              (route["result_code"] as? Int) == 0,
              let summary = route["summary"] as? [String: Any],
              let sections = route["sections"] as? [[String: Any]] else { return nil }

        var points: [(lat: Double, lon: Double, alongM: Double)] = []
        var roads: [(name: String, startM: Double, endM: Double)] = []
        var guideAlongM: [Double] = []
        var sectionBoundsM: [Double] = []
        var running = 0.0
        var last: (lat: Double, lon: Double)?
        func appendPoint(lat: Double, lon: Double) {
            if let last {
                let step = CLLocation(latitude: last.lat, longitude: last.lon)
                    .distance(from: CLLocation(latitude: lat, longitude: lon))
                if step < 1 { return }
                running += step
            }
            last = (lat, lon)
            points.append((lat, lon, running))
        }
        for (sectionIndex, section) in sections.enumerated() {
            for road in section["roads"] as? [[String: Any]] ?? [] {
                let start = running
                let vertexes = road["vertexes"] as? [Any] ?? []
                var i = 0
                while i + 1 < vertexes.count {
                    if let x = (vertexes[i] as? NSNumber)?.doubleValue,
                       let y = (vertexes[i + 1] as? NSNumber)?.doubleValue {
                        appendPoint(lat: y, lon: x)
                    }
                    i += 2
                }
                roads.append((road["name"] as? String ?? "", start, running))
            }
            for guide in section["guides"] as? [[String: Any]] ?? [] {
                guard let gx = (guide["x"] as? NSNumber)?.doubleValue,
                      let gy = (guide["y"] as? NSNumber)?.doubleValue,
                      let nearest = points.min(by: {
                          ($0.lat - gy) * ($0.lat - gy) + ($0.lon - gx) * ($0.lon - gx)
                          < ($1.lat - gy) * ($1.lat - gy) + ($1.lon - gx) * ($1.lon - gx)
                      }) else { continue }
                guideAlongM.append(nearest.alongM)
            }
            if sectionIndex < sections.count - 1 {
                sectionBoundsM.append(running)
            }
        }
        guard points.count > 2 else { return nil }
        return RouteData(distanceM: (summary["distance"] as? NSNumber)?.doubleValue ?? running,
                         durationSec: (summary["duration"] as? NSNumber)?.doubleValue ?? 0,
                         points: points, roads: roads,
                         guideAlongM: guideAlongM, sectionBoundsM: sectionBoundsM)
    }
}

// MARK: - 추천경로 확인 팝업 

/// 추천경로 계획과 전송에 필요한 값을 묶어 지도 확인 팝업에 넘긴다.
struct PendingRoutePlan: Identifiable {
    var id = UUID()
    var plan: KakaoRecommendedRoutePlanner.Plan
    /// 사용자가 원래 고른 수동 경유지. '경유지 없이 전송'에 그대로 쓴다.
    var manualWaypoints: [StopDraft]
    /// 수동 경유지와 자동 경유지를 합친 순서(최대 5개). '이 경로로 전송'에 쓴다.
    var mergedWaypoints: [StopDraft]
    var finalStop: StopDraft
    var switchKm: Double
}

/// 원래 경로와 카카오 추천경로(자동 경유지 적용)를 지도에서 비교하는 팝업.
/// 회색 선(원래 경로), 파란 선(추천경로), 주황 핀(자동 경유지), 빨강 핀(최종 목적지)을 표시한다.
struct RouteCompareSheet: View {
    var pending: PendingRoutePlan
    var onSend: () -> Void
    var onSendWithoutAuto: () -> Void
    var onCancel: () -> Void

    private var plan: KakaoRecommendedRoutePlanner.Plan { pending.plan }

    /// 실제로 경유지에 들어간 자동 경유지만 센다.
    private var autoStops: [StopDraft] {
        pending.mergedWaypoints.filter { $0.isAutoRouteWaypoint == true }
    }

    var body: some View {
        VStack(spacing: 14) {
            Text("추천경로 확인")
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(DriveTheme.textPrimary)
                .frame(maxWidth: .infinity, alignment: .leading)

            RouteCompareMapView(original: plan.originalPoints,
                                recommended: plan.recommendedPoints,
                                autoWaypoints: autoStops.map {
                                    CLLocationCoordinate2D(latitude: $0.place.latitude,
                                                           longitude: $0.place.longitude)
                                },
                                destination: CLLocationCoordinate2D(
                                    latitude: pending.finalStop.place.latitude,
                                    longitude: pending.finalStop.place.longitude))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(Color.gray)
                        .frame(width: 22, height: 5)
                    Text("원래 경로")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Spacer(minLength: 6)
                    Text(summary(distanceM: plan.originalDistanceM,
                                 durationSec: plan.originalDurationSec))
                        .font(.system(size: 13))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                HStack(spacing: 8) {
                    RoundedRectangle(cornerRadius: 2)
                        .fill(DriveTheme.blue)
                        .frame(width: 22, height: 5)
                    Text("카카오 추천경로 (자동 경유지 적용)")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(DriveTheme.textPrimary)
                    Spacer(minLength: 6)
                    Text(summary(distanceM: plan.recommendedDistanceM,
                                 durationSec: plan.recommendedDurationSec))
                        .font(.system(size: 13))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
                HStack(spacing: 8) {
                    Image(systemName: "mappin.circle.fill")
                        .foregroundStyle(DriveTheme.orange)
                    Text("주황 핀: 자동 경유지 \(autoStops.count)곳 · \(Int(pending.switchKm)) km 전 자동 전환")
                        .font(.system(size: 13))
                        .foregroundStyle(DriveTheme.textSecondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 8) {
                DrivePrimaryButton(title: "이 경로로 전송", tint: DriveTheme.blue, enabled: true) {
                    onSend()
                }
                DriveSecondaryButton(title: "경유지 없이 전송") {
                    onSendWithoutAuto()
                }
                DriveTextButton(title: "취소", tint: DriveTheme.textSecondary) {
                    onCancel()
                }
            }
        }
        .padding(18)
        .background(DriveTheme.background)
        .environment(\.colorScheme, .dark)
    }

    /// 거리 · 예상 소요시간.
    private func summary(distanceM: Double, durationSec: Double) -> String {
        let km = distanceM / 1000
        let minutes = Int((durationSec / 60).rounded())
        return String(format: "%.1fkm · 예상 %d분", km, minutes)
    }
}

/// 추천경로선(파랑)과 자동 경유지(주황)·최종 목적지(빨강) 핀을 KNSDK 내장 지도(KNMapView)에 그린다.
struct RouteCompareMapView: UIViewRepresentable {
    var original: [CLLocationCoordinate2D]
    var recommended: [CLLocationCoordinate2D]
    var autoWaypoints: [CLLocationCoordinate2D]
    var destination: CLLocationCoordinate2D

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = UIColor(red: 0.086, green: 0.094, blue: 0.113, alpha: 1)
        container.clipsToBounds = true
        context.coordinator.attachIfNeeded(to: container)
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.attachIfNeeded(to: container)
        context.coordinator.applyRouteIfNeeded()
    }

    static func dismantleUIView(_ container: UIView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator: NSObject {
        var parent: RouteCompareMapView
        private weak var container: UIView?
        #if canImport(KNSDK)
        private weak var mapView: KNMapView?
        #endif
        private var fallbackLabel: UILabel?
        private var retryCount = 0
        private var retryScheduled = false
        private var appliedKey = ""

        init(_ parent: RouteCompareMapView) {
            self.parent = parent
        }

        /// KNSDK 지도(KNMapView)를 한 번만 만든다. KNSDK 초기화 전이거나 아직 크기가 정해지지
        /// 않았으면 잠깐 뒤 다시 시도하고, 끝내 안 되면 지도 자리에 안내 문구를 보여 준다(크래시 없이 동작).
        func attachIfNeeded(to container: UIView) {
            self.container = container
            guard fallbackLabel == nil else { return }
            #if canImport(KNSDK)
            guard mapView == nil else { return }
            guard container.bounds.width > 1, container.bounds.height > 1 else {
                scheduleRetry(for: container)
                return
            }
            if let sdk = KNSDK.sharedInstance(), KNMapIsInitialized(sdk),
               let map = KNMapCreateView(sdk, container.bounds) {
                map.frame = container.bounds
                map.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                map.mapTheme = KNMapNightTheme()
                map.isVisibleTraffic = false
                container.addSubview(map)
                mapView = map
                appliedKey = ""
                applyRouteIfNeeded()
                return
            }
            if retryCount < 24 {
                scheduleRetry(for: container)
                return
            }
            #endif
            showFallback(in: container)
        }

        private func scheduleRetry(for container: UIView) {
            guard !retryScheduled, retryCount < 24 else { return }
            retryScheduled = true
            retryCount += 1
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self, weak container] in
                guard let self, let container else { return }
                self.retryScheduled = false
                if container.window == nil {
                    if self.retryCount < 24 {
                        self.scheduleRetry(for: container)
                    } else {
                        self.showFallback(in: container)
                    }
                    return
                }
                self.attachIfNeeded(to: container)
            }
        }

        /// 지도를 못 띄우는 상태에서도 팝업이 깨지지 않게 안내 문구를 대신 보여 준다.
        private func showFallback(in container: UIView) {
            guard fallbackLabel == nil else { return }
            let label = UILabel()
            label.numberOfLines = 0
            label.textAlignment = .center
            label.font = .systemFont(ofSize: 14, weight: .semibold)
            label.textColor = UIColor(white: 1, alpha: 0.56)
            label.text = "카카오 지도를 표시할 수 없어요\n추천경로 정보는 아래에 그대로 보여요"
            label.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(label)
            NSLayoutConstraint.activate([
                label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
                label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
                label.leadingAnchor.constraint(greaterThanOrEqualTo: container.leadingAnchor, constant: 16),
                label.trailingAnchor.constraint(lessThanOrEqualTo: container.trailingAnchor, constant: -16),
            ])
            fallbackLabel = label
        }

        func detach() {
            #if canImport(KNSDK)
            if let map = mapView {
                KNMapClearOverlays(map)
                map.removeFromSuperview()
            }
            mapView = nil
            #endif
            fallbackLabel?.removeFromSuperview()
            fallbackLabel = nil
        }

        /// 추천경로선·자동 경유지 핀·최종 목적지 핀을 지도에 그리고 화면을 경로 전체에 맞춘다.
        func applyRouteIfNeeded() {
            #if canImport(KNSDK)
            guard let map = mapView, let sdk = KNSDK.sharedInstance() else { return }
            let key = routeKey()
            guard key != appliedKey else { return }
            appliedKey = key

            KNMapClearOverlays(map)

            let originalPoints = parent.original.map { katecPoint(sdk, $0) }
            let routePoints = parent.recommended.map { katecPoint(sdk, $0) }
            var boundsPoints = routePoints + originalPoints

            if originalPoints.count > 1 {
                let line = KNMapCreatePolyline()
                for point in originalPoints {
                    KNMapPolylineAddPoint(line, point)
                }
                line.lineColor = .systemGray
                line.lineWidth = 5
                line.priority = 9
                KNMapAddPolyline(map, line)
            }

            if routePoints.count > 1 {
                let line = KNMapCreatePolyline()
                for point in routePoints {
                    KNMapPolylineAddPoint(line, point)
                }
                line.lineColor = .systemBlue
                line.lineWidth = 5
                line.priority = 10
                KNMapAddPolyline(map, line)
            }

            for (index, coordinate) in parent.autoWaypoints.enumerated() {
                let point = katecPoint(sdk, coordinate)
                boundsPoints.append(point)
                let marker = KNMapCreateMarker(point)
                if let icon = Self.markerIcon(symbol: "mappin.circle.fill", tint: .systemOrange) {
                    marker.icon = icon
                }
                marker.tag = index + 1
                marker.priority = 20
                KNMapAddMarker(map, marker)
            }

            let destinationPoint = katecPoint(sdk, parent.destination)
            boundsPoints.append(destinationPoint)
            let destinationMarker = KNMapCreateMarker(destinationPoint)
            if let icon = Self.markerIcon(symbol: "flag.circle.fill", tint: .systemRed) {
                destinationMarker.icon = icon
            }
            destinationMarker.priority = 21
            KNMapAddMarker(map, destinationMarker)

            guard let first = boundsPoints.first else { return }
            var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
            for point in boundsPoints {
                minX = min(minX, point.x); maxX = max(maxX, point.x)
                minY = min(minY, point.y); maxY = max(maxY, point.y)
            }
            // 핀이 가장자리에 붙지 않도록 여유를 둔다(최소 약 700m).
            let padX = max((maxX - minX) * 0.12, 700)
            let padY = max((maxY - minY) * 0.12, 700)
            KNMapFitRegion(map,
                           FloatPoint(x: minX - padX, y: minY - padY),
                           FloatPoint(x: maxX + padX, y: maxY + padY))
            #endif
        }

        #if canImport(KNSDK)
        /// WGS84 좌표를 KNSDK 지도(KNMapView)가 쓰는 KATEC 평면 좌표로 바꾼다.
        private func katecPoint(_ sdk: KNSDK, _ coordinate: CLLocationCoordinate2D) -> FloatPoint {
            let katec = KNConvertWGS84ToKATEC(sdk, coordinate.longitude, coordinate.latitude)
            return FloatPoint(x: Float(katec.x), y: Float(katec.y))
        }

        private static func markerIcon(symbol: String, tint: UIColor) -> UIImage? {
            let config = UIImage.SymbolConfiguration(pointSize: 28, weight: .bold)
            return UIImage(systemName: symbol, withConfiguration: config)?
                .withTintColor(tint, renderingMode: .alwaysOriginal)
        }
        #endif

        private func routeKey() -> String {
            let first = parent.recommended.first.map { "\($0.latitude),\($0.longitude)" } ?? ""
            let last = parent.recommended.last.map { "\($0.latitude),\($0.longitude)" } ?? ""
            let autos = parent.autoWaypoints
                .map { "\($0.latitude),\($0.longitude)" }.joined(separator: ";")
            return "\(parent.recommended.count)|\(first)|\(last)|\(autos)|\(parent.destination.latitude),\(parent.destination.longitude)"
        }
    }
}
