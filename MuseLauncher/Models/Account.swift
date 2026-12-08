import Foundation

/// One Muse profile. `storeID` is the stable identifier of its persistent
/// WKWebsiteDataStore — keep it for the lifetime of the account or the
/// login cookies/localStorage will be lost.
///
/// v2 fields (avatar / tags / lastURL) were added 2026-12-08. Old accounts
/// saved by v1 (name + storeID + createdAt only) still decode: the custom
/// decoder fills the new fields with defaults.
struct Account: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let storeID: UUID
    var createdAt: Date

    /// Avatar text: 1-2 characters or one emoji. Shown when there is no
    /// avatar image. Defaults to the first character of `name`.
    var avatarText: String?
    /// Avatar image, cropped square JPEG/PNG data. Nil = text avatar.
    var avatarImageData: Data?
    /// Tags, e.g. ["工作", "主账号"]. Used for search filtering.
    var tags: [String]
    /// Last page this account was on, restored when switching back to it.
    /// Nil = open https://muse.ai/ (which is the login page for a new
    /// account with an empty data store).
    var lastURL: String?
    /// Per-account proxy. Password lives in the Keychain, not here.
    var proxy: ProxyConfig?

    var displayAvatarText: String {
        if let avatarText, !avatarText.isEmpty { return avatarText }
        return String(name.prefix(1))
    }

    init(id: UUID = UUID(), name: String, storeID: UUID = UUID(), createdAt: Date = Date(),
         avatarText: String? = nil, avatarImageData: Data? = nil,
         tags: [String] = [], lastURL: String? = nil, proxy: ProxyConfig? = nil) {
        self.id = id
        self.name = name
        self.storeID = storeID
        self.createdAt = createdAt
        self.avatarText = avatarText
        self.avatarImageData = avatarImageData
        self.tags = tags
        self.lastURL = lastURL
        self.proxy = proxy
    }

    enum CodingKeys: String, CodingKey {
        case id, name, storeID, createdAt
        case avatarText, avatarImageData, tags, lastURL, proxy
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        name = try c.decode(String.self, forKey: .name)
        storeID = try c.decode(UUID.self, forKey: .storeID)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
        avatarText = try c.decodeIfPresent(String.self, forKey: .avatarText)
        avatarImageData = try c.decodeIfPresent(Data.self, forKey: .avatarImageData)
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        lastURL = try c.decodeIfPresent(String.self, forKey: .lastURL)
        proxy = try c.decodeIfPresent(ProxyConfig.self, forKey: .proxy)
    }
}
