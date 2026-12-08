import SwiftUI

/// Native dictation sheet. Live interim text while recording, Stop, then
/// Insert into the Muse composer (or Copy if insertion fails).
struct DictationSheet: View {
    @ObservedObject var dictation: DictationManager
    let onInsert: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 16) {
            Text("语音输入")
                .font(.headline)
            if dictation.isRecording {
                Image(systemName: "waveform")
                    .font(.largeTitle)
                    .foregroundStyle(.red)
                Text(dictation.interimText.isEmpty ? "正在听…" : dictation.interimText)
                    .font(.body)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding()
                    .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                Button("停止") {
                    dictation.stop()
                }
                .buttonStyle(.borderedProminent)
            } else {
                let text = dictation.recognizedText
                if !text.isEmpty {
                    Text(text)
                        .font(.body)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                        .background(.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    HStack {
                        Button("插入到输入框") {
                            onInsert(text)
                            dismiss()
                        }
                        .buttonStyle(.borderedProminent)
                        Button("复制") {
                            UIPasteboard.general.string = text
                            dismiss()
                        }
                        .buttonStyle(.bordered)
                    }
                } else if let error = dictation.errorMessage {
                    Text(error)
                        .foregroundStyle(.red)
                        .font(.footnote)
                } else {
                    Text("没有识别到文字，再试一次。")
                        .foregroundStyle(.secondary)
                }
                Button("重新录") {
                    Task { await dictation.start() }
                }
                .buttonStyle(.bordered)
            }
            Button("关闭") { dismiss() }
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .padding(20)
        .presentationDetents([.medium])
    }
}
