import Darwin
import Foundation

/// Time Machine puts an "everyone deny write, delete, …" ACL on everything it backs up. Files copied straight
/// out of a backup keep it, so even their owner can't move them to the Trash. This lifts that exact rule and
/// nothing else: any other deny rule was set on purpose.
enum BackupLock {
    private static let filePermissions = mask([
        ACL_WRITE_DATA, ACL_DELETE, ACL_APPEND_DATA, ACL_WRITE_ATTRIBUTES, ACL_WRITE_EXTATTRIBUTES, ACL_CHANGE_OWNER,
    ])
    /// On a folder the write and append bits mean "add file" and "add subfolder".
    private static let folderPermissions = filePermissions | mask([ACL_DELETE_CHILD])

    /// The fixed UUID of the built-in "everyone" group, ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C.
    private static let everyone = Data([
        0xAB, 0xCD, 0xEF, 0xAB, 0xCD, 0xEF, 0xAB, 0xCD, 0xEF, 0xAB, 0xCD, 0xEF, 0x00, 0x00, 0x00, 0x0C,
    ])

    /// Runs `body` with the rule lifted from the file and its folder. The folder always gets its ACL back.
    /// The file gets it back only if `body` fails, since a locked file in the Trash could not be emptied.
    /// Returns nil, without running `body`, when neither carries the rule.
    static func lifting<T>(for file: URL, _ body: () throws -> T) throws -> T? {
        var info = stat()
        guard lstat(file.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return nil }
        let folder = file.deletingLastPathComponent().path

        let folderACL = lift(folder, folderPermissions)
        defer { restore(folderACL, to: folder) }
        let fileACL = lift(file.path, filePermissions)
        guard folderACL != nil || fileACL != nil else { return nil }
        do {
            let value = try body()
            if let fileACL { acl_free(UnsafeMutableRawPointer(fileACL)) }
            return value
        } catch {
            restore(fileACL, to: file.path)
            throw error
        }
    }

    /// Removes the rule and returns the original ACL, or nil when nothing was changed.
    private static func lift(_ path: String, _ permissions: acl_permset_mask_t) -> acl_t? {
        guard let original = acl_get_file(path, ACL_TYPE_EXTENDED) else { return nil }
        let trimmed = acl_dup(original)
        defer { if let trimmed { acl_free(UnsafeMutableRawPointer(trimmed)) } }
        var changed = false
        // Deleting an entry disturbs the iteration, so it starts over after each one.
        while let current = trimmed, let entry = firstMatch(in: current, permissions) {
            guard acl_delete_entry(current, entry) == 0 else { break }
            changed = true
        }
        if changed, let current = trimmed, acl_set_file(path, ACL_TYPE_EXTENDED, current) == 0 { return original }
        acl_free(UnsafeMutableRawPointer(original))
        return nil
    }

    private static func restore(_ acl: acl_t?, to path: String) {
        guard let acl else { return }
        acl_set_file(path, ACL_TYPE_EXTENDED, acl)
        acl_free(UnsafeMutableRawPointer(acl))
    }

    private static func firstMatch(in acl: acl_t, _ permissions: acl_permset_mask_t) -> acl_entry_t? {
        var entry: acl_entry_t?
        var position = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(acl, position, &entry) == 0, let current = entry {
            position = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            var granted: acl_permset_mask_t = 0
            if acl_get_tag_type(current, &tag) == 0, tag == ACL_EXTENDED_DENY,
               acl_get_permset_mask_np(current, &granted) == 0, granted == permissions,
               isEveryone(current) { return current }
        }
        return nil
    }

    private static func isEveryone(_ entry: acl_entry_t) -> Bool {
        guard let qualifier = acl_get_qualifier(entry) else { return false }
        defer { acl_free(qualifier) }
        return Data(bytes: qualifier, count: everyone.count) == everyone
    }

    private static func mask(_ permissions: [acl_perm_t]) -> acl_permset_mask_t {
        permissions.reduce(0) { $0 | acl_permset_mask_t($1.rawValue) }
    }
}
