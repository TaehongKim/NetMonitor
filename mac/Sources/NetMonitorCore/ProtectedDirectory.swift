import Darwin
import Foundation

/// An already-created private directory. Open it as root in the daemon, never with a client-supplied path.
public final class ProtectedDirectory {
    public enum StorageError: Error { case unsafeDirectory, unsafeFile, invalidName, busy, system(Int32) }
    private let fd: Int32
    private let owner: uid_t

    public init(path: String, owner: uid_t = 0) throws {
        let directory = open(path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { throw StorageError.system(errno) }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
              info.st_uid == owner, info.st_mode & 0o7777 == 0o700 else {
            close(directory); throw StorageError.unsafeDirectory
        }
        fd = directory; self.owner = owner
    }
    deinit { close(fd) }

    private func validate(_ name: String) throws {
        guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 200,
              name.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 || $0 == 46 }) else {
            throw StorageError.invalidName
        }
    }
    /// The lock file remains in place so concurrent processes cannot lock different inodes.
    public func withExclusiveLock<T>(_ body: () throws -> T) throws -> T {
        let file = openat(fd, ".operations.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw StorageError.system(errno) }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == owner, info.st_mode & 0o7777 == 0o600, info.st_nlink == 1 else { throw StorageError.unsafeFile }
        guard flock(file, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { throw StorageError.busy }
            throw StorageError.system(errno)
        }
        defer { flock(file, LOCK_UN) }
        return try body()
    }
    public func read(_ name: String, limit: Int = 1_048_576) throws -> Data? {
        try validate(name)
        let file = openat(fd, name, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        if file < 0 { if errno == ENOENT { return nil }; throw StorageError.system(errno) }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_uid == owner, info.st_mode & 0o7777 == 0o600, info.st_nlink == 1,
              info.st_size >= 0, info.st_size <= limit else { throw StorageError.unsafeFile }
        var result = Data(), buffer = [UInt8](repeating: 0, count: 8192)
        while true {
            let count = Darwin.read(file, &buffer, buffer.count)
            if count == 0 { return result }
            if count < 0 { if errno == EINTR { continue }; throw StorageError.system(errno) }
            guard result.count + count <= limit else { throw StorageError.unsafeFile }
            result.append(contentsOf: buffer.prefix(count))
        }
    }
    public func write(_ data: Data, name: String) throws {
        try validate(name)
        let temporary = ".tmp-" + UUID().uuidString
        let file = openat(fd, temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw StorageError.system(errno) }
        defer { close(file); unlinkat(fd, temporary, 0) }
        guard fchmod(file, 0o600) == 0 else { throw StorageError.system(errno) }
        try data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = Darwin.write(file, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 { if errno == EINTR { continue }; throw StorageError.system(errno) }
                guard count > 0 else { throw StorageError.system(EIO) }
                offset += count
            }
        }
        guard fsync(file) == 0 else { throw StorageError.system(errno) }
        guard renameat(fd, temporary, fd, name) == 0 else { throw StorageError.system(errno) }
        guard fsync(fd) == 0 else { throw StorageError.system(errno) }
    }
}
