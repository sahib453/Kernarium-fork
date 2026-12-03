// SPDX-License-Identifier: GPL-2.0-or-later

import Foundation

/// The root ramdisk of a guest with its own `DeviceIdentity`: an uncompressed
/// newc archive that adds Magisk's `overlay.d` files, then the release's own
/// Magisk ramdisk unchanged. The kernel unpacks both into one root, and
/// Magisk's init adds the `.rc` file to Android's init, which sets the
/// properties at `post-fs-data` (before any app starts) and the device name
/// once Android has booted. The file lives beside the guest's disks and is
/// written again at every start that has an identity (runtime API 58,
/// `android_root_ramdisk`); the release and its system disk never change.
nonisolated enum IdentityRamdisk {
    static let fileName = "identity-root-ramdisk.img"
    static let initFile = "andarium-identity.rc"
    static let propertyFile = "andarium-identity.prop"

    enum Failure: LocalizedError {
        case rootImage(String)

        var errorDescription: String? {
            switch self {
            case let .rootImage(reason): "The release's root image cannot be used: \(reason)"
            }
        }
    }

    /// Writes the guest's root ramdisk into `directory` and returns it.
    static func prepare(identity: DeviceIdentity, rootImage: URL, directory: URL) throws -> URL {
        var archive = Data()
        appendEntry(name: "overlay.d", mode: 0o040750, contents: Data(), inode: 1, to: &archive)
        appendEntry(
            name: "overlay.d/\(initFile)", mode: 0o100644, contents: Data(initScript(identity).utf8), inode: 2,
            to: &archive)
        if !identity.keepsProperties {
            appendEntry(name: "overlay.d/sbin", mode: 0o040750, contents: Data(), inode: 3, to: &archive)
            appendEntry(
                name: "overlay.d/sbin/\(propertyFile)", mode: 0o100644, contents: Data(identity.propertyFile.utf8),
                inode: 4, to: &archive)
        }
        appendEntry(name: "TRAILER!!!", mode: 0, contents: Data(), inode: 0, to: &archive)
        // The next archive starts on a block: the kernel skips the zeros between.
        if archive.count % 512 != 0 { archive.append(Data(count: 512 - archive.count % 512)) }
        archive.append(try magiskRamdisk(rootImage))
        let url = directory.appendingPathComponent(fileName)
        try archive.write(to: url, options: .atomic)
        return url
    }

    /// The init file Magisk injects. `${MAGISKTMP}` is Magisk's own directory,
    /// where the files of `overlay.d/sbin` are put.
    static func initScript(_ identity: DeviceIdentity) -> String {
        let value = identity.trimmed
        var text = "# Andarium device identity\n"
        if !value.keepsProperties {
            text += """

            on post-fs-data
                exec u:r:magisk:s0 0 0 -- ${MAGISKTMP}/magisk resetprop -n --file ${MAGISKTMP}/\(propertyFile)

            """
        }
        if !value.deviceName.isEmpty {
            text += """

            on property:sys.boot_completed=1
                exec_background u:r:magisk:s0 0 0 -- /system/bin/settings put global device_name "\(value.deviceName)"

            """
        }
        return text
    }

    /// The ramdisk bytes of the release's kernel-less boot image v4: one
    /// 4096-byte header page, then `ramdisk_size` bytes.
    static func magiskRamdisk(_ image: URL) throws -> Data {
        let data = try Data(contentsOf: image, options: .mappedIfSafe)
        let page = 4096
        guard data.count > page, data.prefix(8) == Data("ANDROID!".utf8) else {
            throw Failure.rootImage("no boot image header")
        }
        let size = data.subdata(in: 12..<16).withUnsafeBytes { Int(UInt32(littleEndian: $0.loadUnaligned(as: UInt32.self))) }
        guard size > 0, page + size <= data.count else { throw Failure.rootImage("the ramdisk size is invalid") }
        return data.subdata(in: page..<(page + size))
    }

    // MARK: newc archive

    private static func appendEntry(name: String, mode: UInt32, contents: Data, inode: UInt32, to archive: inout Data) {
        let nameBytes = Data(name.utf8) + Data([0])
        let fields: [UInt32] = [
            inode, mode, 0, 0, mode & 0o040000 != 0 ? 2 : 1, 0, UInt32(contents.count),
            0, 0, 0, 0, UInt32(nameBytes.count), 0,
        ]
        var header = "070701"
        for field in fields { header += String(format: "%08X", field) }
        archive.append(Data(header.utf8))
        archive.append(nameBytes)
        pad(&archive)
        archive.append(contents)
        pad(&archive)
    }

    private static func pad(_ archive: inout Data) {
        if archive.count % 4 != 0 { archive.append(Data(count: 4 - archive.count % 4)) }
    }
}
