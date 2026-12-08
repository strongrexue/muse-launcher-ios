import Foundation

/// One Muse profile. `storeID` is the stable identifier of its persistent
/// WKWebsiteDataStore — keep it for the lifetime of the account or the
/// login cookies/localStorage will be lost.
struct Account: Codable, Identifiable, Equatable {
    let id: UUID
    var name: String
    let storeID: UUID
    var createdAt: Date

    init(id: UUID = UUID(), name: String, storeID: UUID = UUID(), createdAt: Date = Date()) {
        self.id = id
        self.name = name
        self.storeID = storeID
        self.createdAt = createdAt
    }
}
