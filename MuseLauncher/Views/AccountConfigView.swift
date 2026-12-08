import SwiftUI
import PhotosUI

/// Per-account config, opened from the drawer's chevron / long-press.
/// Liquid Glass on iOS 26+, standard card style below that.
/// Avatar: 1-2 characters / emoji, or an uploaded square image.
/// Name, tags (comma separated), and proxy — proxy is shown disabled:
/// per-account proxy is a later phase (needs a real proxy config +
/// exit-IP verification, not a fake switch).
struct AccountConfigView: View {
    @ObservedObject var accountStore: AccountStore
    let account: Account
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var avatarText: String
    @State private var tagsText: String
    @State private var avatarImageData: Data?
    @State private var photoItem: PhotosPickerItem?

    init(accountStore: AccountStore, account: Account) {
        self.accountStore = accountStore
        self.account = account
        _name = State(initialValue: account.name)
        _avatarText = State(initialValue: account.avatarText ?? "")
        _tagsText = State(initialValue: account.tags.joined(separator: "，"))
        _avatarImageData = State(initialValue: account.avatarImageData)
    }

    private var tags: [String] {
        tagsText.split { $0 == "," || $0 == "，" || $0 == " " }
            .map { String($0).trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    private var preview: Account {
        var copy = account
        copy.name = name.isEmpty ? account.name : name
        copy.avatarText = avatarText.isEmpty ? nil : avatarText
        copy.avatarImageData = avatarImageData
        copy.tags = tags
        return copy
    }

    var body: some View {
        List {
            Section {
                HStack(spacing: 16) {
                    AvatarView(account: preview, size: 72)
                    VStack(alignment: .leading, spacing: 8) {
                        PhotosPicker(selection: $photoItem, matching: .images) {
                            Label("上传头像图片", systemImage: "photo")
                        }
                        .buttonStyle(.bordered)
                        if avatarImageData != nil {
                            Button("恢复文字头像", role: .destructive) {
                                avatarImageData = nil
                            }
                            .font(.footnote)
                        }
                    }
                }
                .padding(.vertical, 4)
                TextField("头像文字：1-2 个字或一个 Emoji", text: $avatarText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
            } header: {
                Text("头像")
            } footer: {
                Text("不上传图片时，显示这里的文字；留空用名字首字。")
            }

            Section("名称") {
                TextField("账号名称", text: $name)
            }

            Section("标签") {
                TextField("用逗号分隔，如：工作，主账号", text: $tagsText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled(true)
                if !tags.isEmpty {
                    HStack {
                        ForEach(tags, id: \.self) { tag in
                            Text(tag)
                                .font(.caption)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(.secondary.opacity(0.15), in: Capsule())
                        }
                    }
                }
            }

            Section("代理") {
                Label("每账号独立代理是下一期，先不做假开关。", systemImage: "network")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .navigationTitle("账号设置")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("取消") { dismiss() }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("保存") {
                    accountStore.renameAccount(account, to: name)
                    accountStore.updateAccount(
                        account,
                        avatarText: avatarText.isEmpty ? nil : avatarText,
                        avatarImageData: avatarImageData,
                        tags: tags
                    )
                    dismiss()
                }
                .disabled(name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            Task {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    avatarImageData = data
                }
            }
        }
    }
}
