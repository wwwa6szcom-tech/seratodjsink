import Foundation
import CSQLite

/// Current opened rows only, never a playback-history prediction. Caller must
/// independently verify the running 4.0.0 process and window before and after.
public enum LiveDeckSQLite {
    public struct Row: Equatable, Sendable {
        public let number: Int
        public let loaded: Bool
        public let eventID: Int64?
        public let loadedAt: Double?
        public let title: String
        public let artist: String
        public let portableID: String
        public let bpm: Double?
        public let key: String
        /// Serato's per-load ever-played marker, never a live meter.
        public let markedPlayed:Bool?
        /// Device name as recorded for this exact load, not a MIDI endpoint.
        public let device:String?
        fileprivate static func empty(_ n: Int) -> Self {
            .init(number:n,loaded:false,eventID:nil,loadedAt:nil,title:"",artist:"",portableID:"",bpm:nil,key:"",markedPlayed:nil,device:nil)
        }
    }
    public struct Snapshot: Equatable, Sendable {
        public let ok: Bool
        public let state: String
        public let sessionID: Int64?
        public let lastLoaded: Int?
        public let decks: [Row]
        fileprivate static func unavailable(_ state: String) -> Self {
            .init(ok:false,state:state,sessionID:nil,lastLoaded:nil,decks:[])
        }
    }
    private enum ReadError: Error { case failure }
    private final class Deadline {
        let date = ProcessInfo.processInfo.systemUptime + 0.45
    }

    public static var defaultURL: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Serato/Library/master.sqlite")
    }
    public static func read(url: URL = defaultURL, launchTime: Double,
                            now: Double = Date().timeIntervalSince1970) -> Snapshot {
        guard launchTime.isFinite, now.isFinite, launchTime > 0, launchTime <= now+2 else {
            return .unavailable("launch_unverified")
        }
        guard url.isFileURL else { return .unavailable("database_unavailable") }
        var handle: OpaquePointer?
        // No immutable=1: Serato commits new deck events into live WAL.
        // No OPEN_CREATE, no PRAGMA journal changes and no write transactions.
        let result = sqlite3_open_v2(url.path,&handle,SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX,nil)
        defer { if let handle { sqlite3_close(handle) } }
        guard result == SQLITE_OK, let db=handle else { return .unavailable("database_unavailable") }
        let deadline=Deadline()
        sqlite3_busy_timeout(db, 150)
        sqlite3_progress_handler(db,500,{ context in
            guard let context else { return 1 }
            let budget=Unmanaged<Deadline>.fromOpaque(context).takeUnretainedValue()
            return ProcessInfo.processInfo.systemUptime > budget.date ? 1 : 0
        },Unmanaged.passUnretained(deadline).toOpaque())
        defer {
            sqlite3_progress_handler(db,0,nil,nil)
            withExtendedLifetime(deadline) {}
        }
        do {
            try execute(db,"PRAGMA query_only=ON")
            try execute(db,"BEGIN")
            var hasPlayedMarker=false
            var hasDevice=false
            for (table,required) in [
                ("history_session",Set(["id","start_time","end_time"])),
                ("history_entry",Set(["id","session_id","asset_id","deck","start_time","end_time","name","artist","portable_id","bpm","key"]))
            ] {
                let fields=try query(db,"PRAGMA table_info(\(table))"){ text($0,1,limit:500).lowercased() }
                guard required.isSubset(of:Set(fields)) else { return .unavailable("schema_unverified") }
                if table=="history_entry" { hasPlayedMarker=fields.contains("played");hasDevice=fields.contains("device") }
            }
            struct Session {
                let id:Int64?
                let start:Double?
                let end:Double?
            }
            let sessions=try query(db,"SELECT id,start_time,end_time FROM history_session ORDER BY id DESC LIMIT 1"){
                Session(id:integer($0,0),start:number($0,1),end:number($0,2))
            }
            guard let session=sessions.first else { return .unavailable("no_current_session") }
            guard let sid=session.id, let start=session.start, let end=session.end else { return .unavailable("session_unverified") }
            guard end == -1 else { return .unavailable("session_closed") }
            guard start >= launchTime-2,start <= now+2 else { return .unavailable("session_stale") }
            let current=try query(db,"SELECT id FROM history_session WHERE end_time=-1 AND start_time>=? LIMIT 2",bind:{ sqlite3_bind_double($0,1,launchTime-2) }){ integer($0,0) }
            guard current.count==1,current[0]==sid else { return .unavailable("session_ambiguous") }
            let playedExpression=hasPlayedMarker ? "played" : "NULL"
            let deviceExpression=hasDevice ? "device" : "NULL"
            // Serato 4.0.0 may leave older load records open after another
            // track is loaded into the same deck. Read the newest event for
            // each deck, including a closed newest event, so an old orphan
            // cannot either invalidate both decks or resurrect an ejected track.
            let unsupported=try query(db,"SELECT 1 FROM history_entry WHERE session_id=? AND end_time=-1 AND (deck IS NULL OR CAST(deck AS TEXT) NOT IN ('1','2')) LIMIT 1",bind:{ sqlite3_bind_int64($0,1,sid) }){ integer($0,0) }
            guard unsupported.isEmpty else { return .unavailable("deck_unverified") }
            var opened:[Int:Row]=[:]
            for n in [1,2] {
                struct Event {
                    let row:Row
                    let end:Double?
                }
                let events=try query(db,"SELECT id,deck,start_time,name,artist,portable_id,bpm,key,\(playedExpression),end_time,\(deviceExpression) FROM history_entry WHERE session_id=? AND CAST(deck AS TEXT)='\(n)' ORDER BY id DESC LIMIT 1",bind:{ sqlite3_bind_int64($0,1,sid) }){ stmt -> Event in
                    let tempo=number(stmt,6)
                    let row=Row(number:n,loaded:true,eventID:integer(stmt,0),loadedAt:number(stmt,2),
                                title:text(stmt,3,limit:500),artist:text(stmt,4,limit:500),
                                portableID:text(stmt,5,limit:4096,trim:false),
                                bpm:tempo.flatMap { (30...300).contains($0) ? $0 : nil },key:text(stmt,7,limit:64),
                                markedPlayed:integer(stmt,8).flatMap { $0==0 ? false : $0==1 ? true : nil },
                                device:sqlite3_column_type(stmt,10)==SQLITE_TEXT ? text(stmt,10,limit:128) : nil)
                    return Event(row:row,end:number(stmt,9))
                }
                guard let event=events.first else { continue }
                guard event.row.eventID != nil,let at=event.row.loadedAt,let end=event.end,
                      at>=start-2,at<=now+2,end == -1 || (end>=at-2 && end<=now+2)
                else { return .unavailable("load_unverified") }
                if end == -1 { opened[n]=event.row }
            }
            let latest=opened.values.max { a,b in
                if a.loadedAt != b.loadedAt { return (a.loadedAt ?? 0)<(b.loadedAt ?? 0) }
                return (a.eventID ?? 0)<(b.eventID ?? 0)
            }?.number
            return .init(ok:true,state:"current_loaded_state",sessionID:sid,lastLoaded:latest,
                         decks:[opened[1] ?? .empty(1),opened[2] ?? .empty(2)])
        } catch { return .unavailable("database_unavailable") }
    }
    private static func execute(_ db:OpaquePointer,_ sql:String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil)==SQLITE_OK else { throw ReadError.failure }
    }
    private static func query<T>(_ db:OpaquePointer,_ sql:String,
                                 bind:((OpaquePointer)->Int32)?=nil,
                                 row:(OpaquePointer)->T) throws -> [T] {
        var prepared:OpaquePointer?
        defer { if let prepared { sqlite3_finalize(prepared) } }
        guard sqlite3_prepare_v2(db,sql,-1,&prepared,nil)==SQLITE_OK,let stmt=prepared else { throw ReadError.failure }
        if let bind,bind(stmt) != SQLITE_OK { throw ReadError.failure }
        var output:[T]=[]
        var code=sqlite3_step(stmt)
        while code==SQLITE_ROW {
            output.append(row(stmt))
            code=sqlite3_step(stmt)
        }
        guard code==SQLITE_DONE else { throw ReadError.failure }
        return output
    }
    private static func integer(_ stmt:OpaquePointer,_ i:Int32)->Int64? {
        guard sqlite3_column_type(stmt,i)==SQLITE_INTEGER else { return nil }
        let value=sqlite3_column_int64(stmt,i)
        return value>=0 ? value : nil
    }
    private static func number(_ stmt:OpaquePointer,_ i:Int32)->Double? {
        let value:Double?
        switch sqlite3_column_type(stmt,i) {
        case SQLITE_INTEGER,SQLITE_FLOAT: value=sqlite3_column_double(stmt,i)
        case SQLITE_TEXT: value=Double(text(stmt,i,limit:128))
        default: value=nil
        }
        guard let value,value.isFinite else { return nil }
        return value
    }
    private static func text(_ stmt:OpaquePointer,_ i:Int32,limit:Int,trim:Bool=true)->String {
        guard sqlite3_column_type(stmt,i)==SQLITE_TEXT,let raw=sqlite3_column_text(stmt,i) else { return "" }
        let bytes=Int(sqlite3_column_bytes(stmt,i))
        guard bytes<=limit*4,let value=String(bytes:UnsafeBufferPointer(start:raw,count:bytes),encoding:.utf8),
              value.unicodeScalars.count<=limit,!value.contains("\0") else { return "" }
        return trim ? value.trimmingCharacters(in:.whitespacesAndNewlines) : value
    }
}
