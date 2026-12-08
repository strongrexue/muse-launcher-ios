import AVFoundation
import Foundation
import Speech
import SwiftUI

/// Native dictation, because the web mic button never appears in WKWebView.
/// Muse's composer mic uses webkitSpeechRecognition, which is a dead end
/// in WKWebView: the constructor exists but there is no recognition
/// service behind it, so the web hides the button. Safari has it, the
/// launcher does not. The fix is not another UA / permission tweak, it is
/// a native button: record with SFSpeechRecognizer, then insert the text
/// into the web composer with JavaScript.
///
/// Language follows the app language setting (zh-Hans by default, en-US
/// when the user picked English).
@MainActor
final class DictationManager: ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var interimText = ""
    @Published private(set) var finalText = ""
    @Published private(set) var errorMessage: String?

    private var recognizer: SFSpeechRecognizer?
    private var audioEngine: AVAudioEngine?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var locale: Locale

    init(locale: Locale = Locale(identifier: "zh-Hans")) {
        self.locale = locale
    }

    func setLocale(_ locale: Locale) {
        self.locale = locale
    }

    func requestAuthorization() async -> Bool {
        await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { status in
                continuation.resume(returning: status == .authorized)
            }
        }
    }

    func start() async {
        errorMessage = nil
        interimText = ""
        finalText = ""
        guard await requestAuthorization() else {
            errorMessage = "语音识别未授权，请在系统设置里打开。"
            return
        }
        guard let recognizer = SFSpeechRecognizer(locale: locale), recognizer.isAvailable else {
            errorMessage = "当前语言的语音识别不可用。"
            return
        }
        self.recognizer = recognizer
        let audioSession = AVAudioSession.sharedInstance()
        do {
            try audioSession.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audioSession.setActive(true, options: .notifyOthersOnDeactivation)
        } catch {
            errorMessage = "麦克风启动失败：\(error.localizedDescription)"
            return
        }
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        // On-device when the model is downloaded, server otherwise.
        if #available(iOS 13, *) {
            request.requiresOnDeviceRecognition = false
        }
        recognitionRequest = request
        let engine = AVAudioEngine()
        audioEngine = engine
        let inputNode = engine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            request.append(buffer)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            errorMessage = "录音启动失败：\(error.localizedDescription)"
            return
        }
        isRecording = true
        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
                guard let self else { return }
                if let result {
                    let text = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.finalText = text
                        self.interimText = ""
                    } else {
                        self.interimText = text
                    }
                }
                if error != nil {
                    // isFinal may still have delivered text; stop cleanly.
                    self.stop()
                }
            }
        }
    }

    func stop() {
        guard isRecording else { return }
        isRecording = false
        recognitionRequest?.endAudio()
        audioEngine?.stop()
        audioEngine?.inputNode.removeTap(onBus: 0)
        recognitionTask?.cancel()
        recognitionTask = nil
        recognitionRequest = nil
        audioEngine = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        if finalText.isEmpty { finalText = interimText }
        interimText = ""
    }

    var recognizedText: String {
        finalText.isEmpty ? interimText : finalText
    }
}
