#if os(macOS)
import SQLite3

enum SourceDatabase {
    /// 打开失败也可能返回需要释放的句柄。成功时由调用方关闭连接。
    static func open(_ path: String, flags: Int32 = SQLITE_OPEN_READONLY) -> OpaquePointer? {
        var db: OpaquePointer?
        guard sqlite3_open_v2(path, &db, flags, nil) == SQLITE_OK else {
            if let db { sqlite3_close(db) }
            return nil
        }
        return db
    }
}
#endif
