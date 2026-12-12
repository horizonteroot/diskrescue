import Darwin

/// One directory entry as returned by `getattrlistbulk`. `name` points into
/// the reader's buffer and is only valid inside the callback.
struct RawEntry {
    var name: UnsafePointer<CChar>
    var objType: UInt32 = 0
    var devID: Int32 = 0
    var flags: UInt32 = 0
    var modified: Int64 = 0
    var fileID: UInt64 = 0
    var linkCount: UInt32 = 1
    var allocSize: Int64 = 0
    var cloneID: UInt64 = 0
    var extFlags: UInt64 = 0
    var error: UInt32 = 0

    static let typeRegular: UInt32 = 1
    static let typeDirectory: UInt32 = 2

    var isDirectory: Bool { objType == RawEntry.typeDirectory }
    var isRegularFile: Bool { objType == RawEntry.typeRegular }
    /// Cloud placeholder whose content is not on disk. Opening it would make
    /// the system download it.
    var isDataless: Bool { flags & 0x4000_0000 != 0 }
    /// The file's blocks may be shared with an APFS clone.
    var mayShareBlocks: Bool { extFlags & 0x1 != 0 }
}

/// Reads whole directories with `getattrlistbulk`, which returns the name,
/// type and sizes of many entries per system call. This is several times
/// faster than asking for each file's attributes one by one.
///
/// A reader owns its buffer and must stay on one thread.
final class BulkDirectoryReader {
    // <sys/attr.h> constants, spelled out because some of them import into
    // Swift with inconvenient integer types.
    private static let cmnName: UInt32 = 0x0000_0001
    private static let cmnDevID: UInt32 = 0x0000_0002
    private static let cmnObjType: UInt32 = 0x0000_0008
    private static let cmnModTime: UInt32 = 0x0000_0400
    private static let cmnFlags: UInt32 = 0x0004_0000
    private static let cmnFileID: UInt32 = 0x0200_0000
    private static let cmnError: UInt32 = 0x2000_0000
    private static let cmnReturnedAttrs: UInt32 = 0x8000_0000
    private static let fileLinkCount: UInt32 = 0x0000_0001
    private static let fileAllocSize: UInt32 = 0x0000_0004
    private static let extCloneID: UInt32 = 0x0000_0100
    private static let extFlags: UInt32 = 0x0000_0200
    private static let optAttrCmnExtended: UInt64 = 0x20

    private static let bufferSize = 256 * 1024

    private let buffer: UnsafeMutableRawPointer
    private var attributes = attrlist()
    private let options: UInt64

    /// - Parameter extended: also ask for APFS clone identifiers.
    init(extended: Bool) {
        buffer = UnsafeMutableRawPointer.allocate(byteCount: Self.bufferSize, alignment: 8)
        attributes.bitmapcount = UInt16(ATTR_BIT_MAP_COUNT)
        attributes.commonattr = Self.cmnReturnedAttrs | Self.cmnName | Self.cmnDevID
            | Self.cmnObjType | Self.cmnModTime | Self.cmnFlags | Self.cmnFileID | Self.cmnError
        attributes.fileattr = Self.fileLinkCount | Self.fileAllocSize
        if extended {
            attributes.forkattr = Self.extCloneID | Self.extFlags
            options = Self.optAttrCmnExtended
        } else {
            options = 0
        }
    }

    deinit {
        buffer.deallocate()
    }

    /// Calls `body` for every entry of the open directory `fd`.
    /// - Returns: 0 on success, otherwise the `errno` of the failed call.
    func forEachEntry(fd: Int32, _ body: (RawEntry) -> Void) -> Int32 {
        while true {
            let count = getattrlistbulk(fd, &attributes, buffer, Self.bufferSize, options)
            if count == 0 { return 0 }
            if count < 0 {
                if errno == EINTR { continue }
                return errno
            }
            var entryStart = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                let length = Int(entryStart.loadUnaligned(as: UInt32.self))
                var field = entryStart + 4
                let returned = field.loadUnaligned(as: attribute_set_t.self)
                field += MemoryLayout<attribute_set_t>.size

                // Attributes follow in ascending bit order within each group,
                // except the error code, which always comes first.
                var entry: RawEntry?
                var error: UInt32 = 0
                if returned.commonattr & Self.cmnError != 0 {
                    error = field.loadUnaligned(as: UInt32.self)
                    field += 4
                }
                if returned.commonattr & Self.cmnName != 0 {
                    let reference = field.loadUnaligned(as: attrreference_t.self)
                    let name = (field + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
                    entry = RawEntry(name: name)
                    field += MemoryLayout<attrreference_t>.size
                }
                if var entry {
                    entry.error = error
                    if returned.commonattr & Self.cmnDevID != 0 {
                        entry.devID = field.loadUnaligned(as: Int32.self)
                        field += 4
                    }
                    if returned.commonattr & Self.cmnObjType != 0 {
                        entry.objType = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    if returned.commonattr & Self.cmnModTime != 0 {
                        entry.modified = Int64(field.loadUnaligned(as: Int.self))
                        field += 16
                    }
                    if returned.commonattr & Self.cmnFlags != 0 {
                        entry.flags = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    if returned.commonattr & Self.cmnFileID != 0 {
                        entry.fileID = field.loadUnaligned(as: UInt64.self)
                        field += 8
                    }
                    if returned.fileattr & Self.fileLinkCount != 0 {
                        entry.linkCount = field.loadUnaligned(as: UInt32.self)
                        field += 4
                    }
                    if returned.fileattr & Self.fileAllocSize != 0 {
                        entry.allocSize = field.loadUnaligned(as: Int64.self)
                        field += 8
                    }
                    if returned.forkattr & Self.extCloneID != 0 {
                        entry.cloneID = field.loadUnaligned(as: UInt64.self)
                        field += 8
                    }
                    if returned.forkattr & Self.extFlags != 0 {
                        entry.extFlags = field.loadUnaligned(as: UInt64.self)
                        field += 8
                    }
                    body(entry)
                }
                entryStart += length
            }
        }
    }

    /// Whether this system accepts the clone attributes in a bulk read.
    static func supportsExtendedAttributes(at path: String) -> Bool {
        let fd = open(path, O_RDONLY | O_DIRECTORY)
        guard fd >= 0 else { return false }
        defer { close(fd) }
        let reader = BulkDirectoryReader(extended: true)
        let count = getattrlistbulk(fd, &reader.attributes, reader.buffer, bufferSize, reader.options)
        return count >= 0
    }
}
