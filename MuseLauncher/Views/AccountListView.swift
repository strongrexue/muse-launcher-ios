import SwiftUI

struct AccountListView: View {
    @ObservedObject var accountStore: AccountStore
    let currentAccountID: UUID
    let onSelect: (Account) -> Void
    let onRequestDelete: (Account) -> Void

    @State private var draftName = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        List {
            Section("添加账号") {
                HStack {
                    TextField("账号名称（例如：主号 / 小号）", text: $draftName)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(addAccount)
                    Button("添加") { addAccount() }
                        .disabled(draftName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }

            Section("已有账号（每个账号独立登录态）") {
                ForEach(accountStore.accounts) { account in
                    HStack {
                        Button {
                            onSelect(account)
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: account.id == currentAccountID ? "checkmark.circle.fill" : "circle")
                                    .foregroundStyle(account.id == currentAccountID ? .blue : .secondary)
                                VStack(alignment: .leading) {
                                    Text(account.name)
                                    Text(account.createdAt, style: .date)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .buttonStyle(.plain)

                        Spacer()

                        Button(role: .destructive) {
                            onRequestDelete(account)
                        } label: {
                            Image(systemName: "trash")
                        }
                        .buttonStyle(.plain)
                    }
                }
                .onDelete { indexSet in
                    if let first = indexSet.first {
                        onRequestDelete(accountStore.accounts[first])
                    }
                }
            }
        }
        .navigationTitle("账号")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("完成") { dismiss() }
            }
        }
    }

    private func addAccount() {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let account = accountStore.addAccount(name: name)
        draftName = ""
        onSelect(account)
    }
}
