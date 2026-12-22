import CSQLCipher
import Foundation

/// One connection to an encrypted SQLite file. This file and CSQLCipher are the
/// only ones that know which library does the encryption. Not thread-safe:
/// `MessageStore` uses it from its own queue only.
final class Database {
    private let handle: OpaquePointer

    /// Opens or creates `url`, or a database that lives in memory only when it is nil.
    /// Throws `keyRejected` before anything is written when the key does not fit.
    init(url: URL?, key: Data) throws(StoreError) {
        guard key.count == Int(LSQ_KEY_BYTES) else { throw .invalidKey }
        var opened: OpaquePointer?
        func open(_ path: UnsafePointer<CChar>) -> Int32 {
            key.withUnsafeBytes { lsq_open(path, $0.bindMemory(to: UInt8.self).baseAddress!, &opened) }
        }
        let code = url.map { $0.withUnsafeFileSystemRepresentation { open($0!) } } ?? open(":memory:")
        guard let opened else { throw .database(code: code, message: "out of memory") }
        handle = opened
        // deinit closes the handle when one of these throws.
        try check(code)
        let keyCode = lsq_check_key(handle)
        if keyCode & 0xFF == LSQ_NOTADB { throw .keyRejected }
        try check(keyCode)
    }

    deinit {
        lsq_close(handle)
    }

    /// Runs SQL that returns nothing and carries no values.
    func execute(_ sql: String) throws(StoreError) {
        try check(lsq_exec(handle, sql))
    }

    func prepare(_ sql: String) throws(StoreError) -> Statement {
        var statement: OpaquePointer?
        try check(lsq_prepare(handle, sql, &statement))
        guard let statement else { throw .database(code: LSQ_OK, message: "empty statement") }
        return Statement(statement, of: self)
    }

    /// The first column of the first row.
    func integer(_ sql: String) throws(StoreError) -> Int {
        let statement = try prepare(sql)
        return try statement.step() ? Int(statement.integer(0)) : 0
    }

    /// Runs `body` so that all of its changes reach the file, or none.
    func transaction(_ body: () throws(StoreError) -> Void) throws(StoreError) {
        try execute("BEGIN IMMEDIATE")
        do throws(StoreError) {
            try body()
            try execute("COMMIT")
        } catch {
            // SQLite has already rolled back after some errors, such as a full disk.
            try? execute("ROLLBACK")
            throw error
        }
    }

    fileprivate func check(_ code: Int32) throws(StoreError) {
        guard code == LSQ_OK || code == LSQ_ROW || code == LSQ_DONE else {
            throw .database(code: code, message: String(cString: lsq_errmsg(handle)))
        }
    }
}

/// A prepared statement. Parameters count from 1 and columns from 0, as in SQLite.
final class Statement {
    private let handle: OpaquePointer
    /// Keeps the connection open for as long as the statement lives.
    private let database: Database

    fileprivate init(_ handle: OpaquePointer, of database: Database) {
        self.handle = handle
        self.database = database
    }

    deinit {
        lsq_finalize(handle)
    }

    func bind(_ index: Int32, _ value: String?) throws(StoreError) {
        guard var value else { return try database.check(lsq_bind_null(handle, index)) }
        let code = value.withUTF8 { utf8 in
            // An empty string may have no address, and SQLite reads a null pointer as NULL.
            guard let base = utf8.baseAddress else { return lsq_bind_text(handle, index, "", 0) }
            return base.withMemoryRebound(to: CChar.self, capacity: utf8.count) {
                lsq_bind_text(handle, index, $0, Int64(utf8.count))
            }
        }
        try database.check(code)
    }

    func bind(_ index: Int32, _ value: Data) throws(StoreError) {
        let code = value.withUnsafeBytes { bytes in
            // Empty data may have no address, and SQLite reads a null pointer as NULL.
            guard let base = bytes.baseAddress else { return lsq_bind_blob(handle, index, "", 0) }
            return lsq_bind_blob(handle, index, base, Int64(bytes.count))
        }
        try database.check(code)
    }

    func bind(_ index: Int32, _ value: Int?) throws(StoreError) {
        guard let value else { return try database.check(lsq_bind_null(handle, index)) }
        try bind(index, Int64(value))
    }

    func bind(_ index: Int32, _ value: Int64) throws(StoreError) {
        try database.check(lsq_bind_int(handle, index, value))
    }

    func bind(_ index: Int32, _ value: Bool) throws(StoreError) {
        try bind(index, value ? 1 : 0 as Int64)
    }

    /// Moves to the next row; false when there is none.
    func step() throws(StoreError) -> Bool {
        let code = lsq_step(handle)
        try database.check(code)
        return code == LSQ_ROW
    }

    /// Runs a statement that changes the file and makes it ready for new values. True when
    /// it returned a row, which only a statement with RETURNING does.
    @discardableResult
    func run() throws(StoreError) -> Bool {
        defer { lsq_reset(handle) }
        return try step()
    }

    /// Makes a statement that was stepped through ready for new values.
    func reset() {
        lsq_reset(handle)
    }

    func integer(_ column: Int32) -> Int64 {
        lsq_column_int(handle, column)
    }

    func bool(_ column: Int32) -> Bool {
        integer(column) != 0
    }

    /// Nil for zero as well: no size that the store keeps is zero.
    func optionalInteger(_ column: Int32) -> Int? {
        let value = integer(column)
        return value == 0 ? nil : Int(value)
    }

    func data(_ column: Int32) -> Data {
        var bytes: Int64 = 0
        guard let data = lsq_column_blob(handle, column, &bytes) else { return Data() }
        return Data(bytes: data, count: Int(bytes))
    }

    func string(_ column: Int32) -> String {
        optionalString(column) ?? ""
    }

    func optionalString(_ column: Int32) -> String? {
        var bytes: Int64 = 0
        guard let text = lsq_column_text(handle, column, &bytes) else { return nil }
        return String(decoding: UnsafeBufferPointer(start: text, count: Int(bytes)), as: UTF8.self)
    }
}

/// Which encryption library the store runs on.
public enum StoreLibrary {
    /// The ID of the SQLite source it was built from. The copy in LightCore's Go
    /// archive has another one; `LinkCheck` compares them.
    public static var sourceID: String { String(cString: lsq_source_id()) }
}
