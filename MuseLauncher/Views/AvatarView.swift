import SwiftUI

/// Account avatar: uploaded image if set, otherwise 1-2 characters / emoji
/// on a soft tint. The default (no custom avatar) is the first character
/// of the account name, not a uniform "m" for every account.
struct AvatarView: View {
    let account: Account
    var size: CGFloat = 48

    var body: some View {
        Group {
            if let data = account.avatarImageData, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                Text(account.displayAvatarText)
                    .font(.system(size: size * 0.42, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .background(
            account.avatarImageData == nil
                ? AnyShapeStyle(LinearGradient(
                    colors: AvatarView.gradientColors(for: account.id),
                    startPoint: .topLeading, endPoint: .bottomTrailing))
                : AnyShapeStyle(Color.clear)
        )
        .clipShape(RoundedRectangle(cornerRadius: size * 0.28, style: .continuous))
    }

    /// Stable soft gradient per account id, so each account keeps its colour.
    static func gradientColors(for id: UUID) -> [Color] {
        let palettes: [[Color]] = [
            [.blue, .purple],
            [.green, .teal],
            [.orange, .pink],
            [.indigo, .blue],
            [.pink, .red],
            [.teal, .green],
        ]
        let idx = abs(id.hashValue) % palettes.count
        return palettes[idx]
    }
}
