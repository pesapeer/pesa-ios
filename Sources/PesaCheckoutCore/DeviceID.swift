import Foundation

/// The random ID this install of the app sends with a payment. Pesa's fraud
/// checks count the cards tried from one device with it.
///
/// The ID is made once and kept in a file in the app's Application Support
/// directory. It names the install: it is not the phone's hardware ID or the
/// advertising ID, and it says nothing about the person. Removing the app
/// removes it.
enum DeviceID {
    /// The saved ID, or a new one that is saved first. Nil when the ID
    /// cannot be kept: an ID that changes at every launch would count as a
    /// new device each time.
    static func load(in directory: URL? = defaultDirectory()) -> String? {
        guard let directory else { return nil }
        let file = directory.appendingPathComponent("device-id")
        if let saved = try? String(contentsOf: file, encoding: .utf8), UUID(uuidString: saved) != nil {
            return saved
        }
        let id = UUID().uuidString.lowercased()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try id.write(to: file, atomically: true, encoding: .utf8)
        } catch {
            return nil
        }
        return id
    }

    static func defaultDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("co.pesa.checkout", isDirectory: true)
    }
}
