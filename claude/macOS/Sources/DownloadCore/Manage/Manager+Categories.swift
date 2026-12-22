import Foundation

extension DownloadManager {
    public func save(_ category: DownloadCategory) {
        var category = category
        category.fileTypes = category.fileTypes
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: " .")).lowercased() }.filter { !$0.isEmpty }
        if let index = categories.firstIndex(where: { $0.id == category.id }) { categories[index] = category } else { categories.append(category) }
        scheduleSave()
    }

    /// Its downloads stay in the list and in their folder.
    public func deleteCategory(_ id: UUID) {
        categories.removeAll { $0.id == id }
        for item in items where item.categoryID == id { change(item.id) { $0.categoryID = nil } }
        for open in pending where open.categoryID == id { changePending(open.id) { $0.categoryID = nil } }
        scheduleSave()
    }

    /// A nil password keeps the saved one.
    public func save(_ login: SiteLogin, password: String?) throws {
        if let password { try dependencies.credentials.setPassword(password, for: login.id) }
        if let index = logins.firstIndex(where: { $0.id == login.id }) { logins[index] = login } else { logins.append(login) }
        scheduleSave()
    }

    public func deleteLogin(_ id: UUID) throws {
        try dependencies.credentials.setPassword(nil, for: id)
        logins.removeAll { $0.id == id }
        for item in items where item.loginID == id { change(item.id) { $0.loginID = nil } }
        scheduleSave()
    }
}
