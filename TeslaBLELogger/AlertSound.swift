import Foundation
import Combine
import AVFoundation
#if canImport(UIKit)
import UIKit
#endif
#if canImport(CallKit)
import CallKit
#endif

// MARK: - 통화 중 음성 안내 차단
//
// 주행 중 전화를 하면 내비 음성 안내가 통화에 섮여 들리지 않게, 통화 중에는
// 앱 비프·TTS와 카카오 음성 안내를 모두 쉬운다(2026-12-18 요청).
// 통화 종료는 CXCallObserver가 알려 주므로 따로 조작하지 않아도 바로 돌아온다.

/// 지금 통화 중인지. 카카오 음성 안내 판단(`nonisolated`)에서도 읽어야 해서 잠금으로 감싼다.
enum CallState {
    private static let lock = NSLock()
    private static var onCall = false

    static var isOnCall: Bool {
        lock.lock()
        defer { lock.unlock() }
        return onCall
    }

    fileprivate static func set(_ value: Bool) {
        lock.lock()
        onCall = value
        lock.unlock()
    }
}

#if canImport(CallKit)
/// 통화 시작·종료를 감시해 `CallState`를 갱신한다.
final class CallObserver: NSObject, CXCallObserverDelegate {
    static let shared = CallObserver()
    private let observer = CXCallObserver()

    private override init() {
        super.init()
        observer.setDelegate(self, queue: .main)
        update(observer.calls)
    }

    private func update(_ calls: [CXCall]) {
        let onCall = calls.contains { !$0.hasEnded }
        let wasOnCall = CallState.isOnCall
        CallState.set(onCall)
        // 통화가 막 시작됐으면 이미 울리던 안내를 바로 끊는다.
        if onCall, !wasOnCall {
            Task { @MainActor in AlertSound.shared.stopSpeaking() }
        }
    }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        update(callObserver.calls)
    }
}
#endif

// MARK: - 단속 알림음 (TesDrive 스타일, 자체 생성)
//
// 저작권 있는 음원을 복제하지 않고 사인파 비프를 직접 합성한다.
// - 카메라 접근: 부드러운 2연 비프(880Hz) + 한국어 음성 안내 1회
//   (800m 진입 시, 300m 이내에서 한 번 더 짧게)
// - 제한속도 초과: 빠른 3연 비프(1320Hz)를 4초 간격 반복 + 진동,
//   음성 "속도를 줄이세요"는 20초 간격으로만
// 음성 안내는 AVSpeechSynthesizer(ko-KR)로 가능해 함께 구현했다.
// 오디오 세션은 .playback + .mixWithOthers라 무음 스위치와 무관하게 들리고,
// 재생 중인 음악은 작아지지 않고 그대로 유지된다(ducking 없음).
// PiP와 같은 카테고리를 써서 서로 세션을 뺏지 않는다.

@MainActor
final class AlertSound {
    static let shared = AlertSound()

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private let synthesizer = AVSpeechSynthesizer()
    private var engineReady = false

    private var announcedKey: String?
    private var announcedClose = false
    private var lastOverBeep: Date = .distantPast
    private var lastOverVoice: Date = .distantPast

    private init() {
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: nil)
        #if canImport(CallKit)
        // 카카오 안내만 쓰는 날에도 통화 감시가 켜져 있게 미리 만들어 둔다.
        _ = CallObserver.shared
        #endif
    }

    // MARK: 공개 API

    /// 단속 카메라가 안내 범위에 들어올 때/가까워질 때 호출한다. 중복 안내는 내부에서 막는다.
    func cameraApproach(name: String, limitKmh: Int?, distanceM: Double) {
        let key = "\(name)|\(limitKmh ?? 0)"
        if announcedKey != key {
            announcedKey = key
            announcedClose = distanceM <= 300
            beep(frequency: 880, count: 2, duration: 0.12, gap: 0.09)
            let limitText = limitKmh.map { " 제한속도 \($0)킬로미터입니다." } ?? ""
            speak("전방에 \(name)가 있습니다.\(limitText)")
        } else if !announcedClose, distanceM <= 300 {
            announcedClose = true
            beep(frequency: 880, count: 2, duration: 0.12, gap: 0.09)
        }
    }

    /// 제한속도 초과 상태일 때 반복 호출해도 내부 간격으로 조절된다.
    /// force=true면 경고가 켜지는 순간이라 간격과 무관하게 바로 울린다(0.7.135).
    func overSpeed(limitKmh: Int?, force: Bool = false) {
        let now = Date()
        if force || now.timeIntervalSince(lastOverBeep) > 4 {
            lastOverBeep = now
            beep(frequency: 1320, count: 3, duration: 0.09, gap: 0.06)
            #if canImport(UIKit)
            UINotificationFeedbackGenerator().notificationOccurred(.warning)
            #endif
        }
        if now.timeIntervalSince(lastOverVoice) > 20 {
            lastOverVoice = now
            speak("제한속도를 초과했습니다. 속도를 줄이세요.")
        }
    }

    /// 과속 경고가 꺼지면 다음 켜짐 때 비프·음성이 바로 나갈 수 있게 간격을 초기화한다.
    func overSpeedCleared() {
        lastOverBeep = .distantPast
        lastOverVoice = .distantPast
    }

    /// 안내가 끝나면 다음 카메라를 새로 안내할 수 있게 초기화한다.
    func cameraCleared() {
        announcedKey = nil
        announcedClose = false
    }

    /// 통화가 시작되면 진행 중인 비프·음성을 바로 멈춘다(설정은 그대로 둔다).
    func stopSpeaking() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        if player.isPlaying { player.stop() }
    }

    // MARK: 비프 합성

    private func beep(frequency: Double, count: Int, duration: Double, gap: Double) {
        // 통화 중에는 내비 음성 안내를 울리지 않는다.
        guard !CallState.isOnCall else { return }
        // 과속 단속 경고(마스터)가 꺼져 있으면 비프를 울리지 않는다.
        // (0.7.69부터 단속 경고음은 과속 단속 경고에 통합됐다)
        guard DriveSettings.cameraAlerts else { return }
        guard prepareEngine(), let buffer = makeBuffer(frequency: frequency, count: count,
                                                       duration: duration, gap: gap) else { return }
        // 설정 > 경고음 볼륨(0.0~1.0)을 반영한다.
        player.volume = Float(DriveSettings.alertVolume)
        player.scheduleBuffer(buffer, at: nil, options: [])
        if !player.isPlaying { player.play() }
    }

    private func prepareEngine() -> Bool {
        if engineReady, engine.isRunning { return true }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            if !engine.isRunning { try engine.start() }
            engineReady = true
            return true
        } catch {
            return false
        }
    }

    private func makeBuffer(frequency: Double, count: Int, duration: Double, gap: Double) -> AVAudioPCMBuffer? {
        let sampleRate = 44_100.0
        let toneFrames = Int(sampleRate * duration)
        let gapFrames = Int(sampleRate * gap)
        let totalFrames = count * toneFrames + max(0, count - 1) * gapFrames
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalFrames)),
              let channel = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(totalFrames)
        for index in 0..<totalFrames { channel[index] = 0 }
        for beepIndex in 0..<count {
            let start = beepIndex * (toneFrames + gapFrames)
            for frame in 0..<toneFrames {
                let t = Double(frame) / sampleRate
                // 클릭 노이즈 방지용 페이드 인/아웃
                let envelope = min(1.0, min(Double(frame), Double(toneFrames - frame)) / (sampleRate * 0.01))
                channel[start + frame] = Float(sin(2 * .pi * frequency * t) * 0.5 * envelope)
            }
        }
        return buffer
    }

    // MARK: 음성 안내

    private func speak(_ text: String) {
        // 통화 중에는 말하지 않는다. 통화가 끝나면 다시 정상으로 돌아온다.
        guard !CallState.isOnCall else { return }
        // 설정에서 음성 안내 멘트를 끄면 말하지 않는다.
        guard DriveSettings.voiceGuide, DriveSettings.cameraAlerts else { return }
        _ = prepareEngine()
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "ko-KR")
        utterance.rate = 0.52
        // 설정 > 안내 멘트 볼륨(0.0~1.0)을 반영한다.
        utterance.volume = Float(DriveSettings.voiceVolume)
        synthesizer.speak(utterance)
    }
}

// MARK: - 과속 경고 단일 판정 (0.7.135)
//
// 깜빡임(대시보드·PiP)과 경고음이 서로 다른 기준으로 돌던 것을 하나로 합쳤다.
// 기준은 사용자가 설정한 퍼센트 하나뿐이다: 단속 카메라가 잡힌 상태에서
// 표시 속도 >= 제한속도 × (1 + 설정 퍼센트)이면 경고가 켜진다.
// AppModel이 BLE 샘플·폰 GPS 콜백마다 update를 불러 판정하고,
// 켜지는 순간 앱 비프를 울리고 켜져 있는 동안 4초 간격으로 반복한다.
// 카카오 SDK 과속 경고음(.alert)은 KakaoSafety에서 차단하므로 이중으로 울리지 않고,
// 카메라 접근 멘트(.safety)는 그대로 유지된다. OSM 대체 경로도 이 판정만 쓴다.

@MainActor
final class OverSpeedWarning: ObservableObject {
    static let shared = OverSpeedWarning()

    /// 지금 과속 경고가 켜져 있는지. 대시보드·PiP 깜빡임이 이 값을 그대로 본다.
    @Published private(set) var isActive = false

    private init() {}

    /// AppModel이 샘플·위치 갱신마다 부른다. active는 설정 퍼센트 기준 판정 결과다.
    func update(active: Bool, limitKmh: Int?) {
        if active {
            if !isActive {
                isActive = true
                // 켜지는 순간 바로 울려 깜빡임 시작과 첫 소리를 맞춘다.
                AlertSound.shared.overSpeed(limitKmh: limitKmh, force: true)
            } else {
                // 켜져 있는 동안은 AlertSound 내부 4초 간격으로 반복된다.
                AlertSound.shared.overSpeed(limitKmh: limitKmh)
            }
        } else if isActive {
            isActive = false
            AlertSound.shared.overSpeedCleared()
        }
    }

    /// 하차·연결 끊김 등으로 경고를 즉시 끈다.
    func reset() {
        update(active: false, limitKmh: nil)
    }
}
