// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// What one Android says it is: the model, brand and manufacturer apps read
/// (`Build.MODEL`, `BRAND`, `MANUFACTURER`) and the device name it shows on
/// the network. Each guest keeps its own in `device-identity.json` beside its
/// disks; an empty field keeps the image's value. The system image is shared
/// and never changes: a start applies the values through the guest's own root
/// ramdisk (`IdentityRamdisk`), so a guest with any value boots with Magisk.
nonisolated struct DeviceIdentity: Codable, Equatable, Sendable {
    var model = ""
    var brand = ""
    var manufacturer = ""
    var deviceName = ""

    static let fileName = "device-identity.json"
    static let maximumLength = 40

    /// The image's own values, which an empty field keeps.
    static let stock = DeviceIdentity(
        model: "Andarium Virtual Device", brand: "Andarium", manufacturer: "Kernarium", deviceName: "")

    /// The guest this process runs; set once at launch.
    nonisolated(unsafe) static var directory: URL?

    var isEmpty: Bool { trimmed == DeviceIdentity() }

    var trimmed: DeviceIdentity {
        DeviceIdentity(
            model: model.trimmingCharacters(in: .whitespaces),
            brand: brand.trimmingCharacters(in: .whitespaces),
            manufacturer: manufacturer.trimmingCharacters(in: .whitespaces),
            deviceName: deviceName.trimmingCharacters(in: .whitespaces))
    }

    /// Whether the model, brand and manufacturer are all the image's.
    var keepsProperties: Bool {
        let value = trimmed
        return value.model.isEmpty && value.brand.isEmpty && value.manufacturer.isEmpty
    }

    /// ASCII letters, digits, spaces and `. - _ ( ) + ,`, at most 40: the
    /// values go into an Android property file and an init command line.
    static func isValid(_ value: String) -> Bool {
        let text = value.trimmingCharacters(in: .whitespaces)
        guard text.count <= maximumLength else { return false }
        return text.unicodeScalars.allSatisfy {
            ($0.isASCII && CharacterSet.alphanumerics.contains($0)) || " .-_()+,".unicodeScalars.contains($0)
        }
    }

    var isValid: Bool {
        [model, brand, manufacturer, deviceName].allSatisfy(Self.isValid)
    }

    static func load(from directory: URL) -> DeviceIdentity {
        let url = directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url),
              let identity = try? JSONDecoder().decode(DeviceIdentity.self, from: data),
              identity.isValid
        else { return DeviceIdentity() }
        return identity.trimmed
    }

    /// Writes the values, or removes the file when every field is empty.
    func save(to directory: URL) throws {
        let url = directory.appendingPathComponent(Self.fileName)
        let value = trimmed
        if value.isEmpty {
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
            return
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(value).write(to: url, options: .atomic)
    }

    /// The property file Magisk's `resetprop` loads at `post-fs-data`, before
    /// any app starts: each value for `ro.product.<key>` and every partition's
    /// copy of it, so no source disagrees.
    var propertyFile: String {
        let value = trimmed
        var lines = ["# Andarium device identity"]
        let partitions = ["", "system.", "vendor.", "product.", "system_ext.", "odm.", "bootimage."]
        for (key, text) in [("model", value.model), ("brand", value.brand), ("manufacturer", value.manufacturer)]
        where !text.isEmpty {
            for partition in partitions { lines.append("ro.product.\(partition)\(key)=\(text)") }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    struct Preset: Identifiable, Sendable {
        let name: String
        let identity: DeviceIdentity
        var id: String { name }
    }

    static let presets: [Preset] = [
        Preset(name: "Pixel 8", identity: DeviceIdentity(model: "Pixel 8", brand: "google", manufacturer: "Google")),
        Preset(name: "Pixel 9 Pro", identity: DeviceIdentity(model: "Pixel 9 Pro", brand: "google", manufacturer: "Google")),
        Preset(name: "Galaxy S24", identity: DeviceIdentity(model: "SM-S921B", brand: "samsung", manufacturer: "samsung")),
        Preset(name: "OnePlus 12", identity: DeviceIdentity(model: "CPH2581", brand: "OnePlus", manufacturer: "OnePlus")),
    ]
}
