import XCTest
import CSQLite
@testable import ShadyCore

final class LiveDeckSQLiteTests: XCTestCase {
    private let launch=1_700_000_000.0
    private var path:URL!
    private var writer:OpaquePointer?
    override func setUpWithError() throws {
        path=FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString+".sqlite")
        XCTAssertEqual(sqlite3_open(path.path,&writer),SQLITE_OK)
        sql("""
        PRAGMA journal_mode=WAL;
        CREATE TABLE history_session(id INTEGER PRIMARY KEY,start_time INTEGER,end_time INTEGER);
        CREATE TABLE history_entry(id INTEGER PRIMARY KEY,session_id INTEGER,asset_id INTEGER,
          deck TEXT,start_time INTEGER,end_time INTEGER,played INTEGER,name TEXT,artist TEXT,portable_id TEXT,bpm REAL,key TEXT);
        INSERT INTO history_session VALUES(1,1699900000,-1),(2,1700000010,-1);
        """)
    }
    override func tearDownWithError() throws {
        sqlite3_close(writer)
        for suffix in ["","-shm","-wal"] { try? FileManager.default.removeItem(atPath:path.path+suffix) }
    }
    private func sql(_ statement:String,file:StaticString=#filePath,line:UInt=#line) {
        XCTAssertEqual(sqlite3_exec(writer,statement,nil,nil,nil),SQLITE_OK,file:file,line:line)
    }
    private func read(launchTime:Double?=nil)->LiveDeckSQLite.Snapshot {
        LiveDeckSQLite.read(url:path,launchTime:launchTime ?? launch,now:launch+1000)
    }
    func testCurrentWALLoadReplaceEject() {
        let empty=read(); XCTAssertTrue(empty.ok); XCTAssertEqual(empty.decks.map(\.loaded),[false,false])
        sql("""
        INSERT INTO history_entry VALUES(10,2,1,'1',1700000015,-1,1,'First','Artist','Music/1.mp3',110,'8A');
        INSERT INTO history_entry VALUES(11,2,2,'2',1700000020,-1,0,'Second','Artist',' Music/2.mp3 ',120,'8A');
        """)
        let loaded=read()
        XCTAssertEqual(loaded.lastLoaded,2)
        XCTAssertEqual(loaded.decks.map(\.markedPlayed),[true,false])
        XCTAssertEqual(loaded.decks.map(\.title),["First","Second"])
        XCTAssertEqual(loaded.decks.last?.portableID," Music/2.mp3 ")
        sql("BEGIN; UPDATE history_entry SET name='uncommitted' WHERE id=11;")
        XCTAssertEqual(read(),loaded)
        sql("ROLLBACK; UPDATE history_entry SET played=1 WHERE id=11;")
        XCTAssertEqual(read().decks.last?.markedPlayed,true)
        XCTAssertEqual(read().decks.last?.eventID,11)
        sql("UPDATE history_entry SET end_time=1700000030 WHERE id=11;")
        XCTAssertEqual(read().lastLoaded,1)
        XCTAssertEqual(read().decks.map(\.loaded),[true,false])
    }
    func testStaleAndConflictRejected() {
        XCTAssertEqual(read(launchTime:launch+500).state,"session_stale")
        sql("INSERT INTO history_session VALUES(3,1700000020,-1);")
        XCTAssertEqual(read().state,"session_ambiguous")
        sql("UPDATE history_session SET end_time=1700000050 WHERE id=3;")
        XCTAssertEqual(read().state,"session_closed")
    }
    func testOrphanedOpenLoadDoesNotInvalidateNewerLoadOrResurrectAfterEject() {
        sql("""
        INSERT INTO history_entry VALUES(10,2,1,'1',1700000015,-1,0,'First','Artist','Music/1.mp3',110,'8A');
        INSERT INTO history_entry VALUES(11,2,2,'1',1700000020,-1,0,'Duplicate','Artist','Music/2.mp3',120,'8A');
        INSERT INTO history_entry VALUES(12,2,3,'2',1700000018,-1,1,'Other deck','Artist','Music/3.mp3',110,'8A');
        """)
        let loaded=read()
        XCTAssertTrue(loaded.ok)
        XCTAssertEqual(loaded.decks[0].eventID,11)
        XCTAssertEqual(loaded.decks[0].title,"Duplicate")
        XCTAssertEqual(loaded.decks[1].eventID,12)
        sql("UPDATE history_entry SET end_time=1700000040 WHERE id=11;")
        XCTAssertTrue(read().ok)
        XCTAssertFalse(read().decks[0].loaded)
        sql("UPDATE history_entry SET deck='3',end_time=-1 WHERE id=11;")
        XCTAssertEqual(read().state,"deck_unverified")
    }
    func testHardwareDeviceAndRepeatedSameTimestampLoadsUseNewestEvent() {
        sql("ALTER TABLE history_entry ADD COLUMN device TEXT;")
        sql("""
        INSERT INTO history_entry VALUES(10,2,1,'1',1700000015,-1,1,'Same title','Artist','Music/1.mp3',110,'8A','PIONEER DJM-S11');
        INSERT INTO history_entry VALUES(11,2,2,'1',1700000015,-1,0,'Same title','Artist','Music/2.mp3',120,'8A','PIONEER DJM-S11');
        INSERT INTO history_entry VALUES(12,2,3,'2',1700000015,-1,1,'Other deck','Artist','Music/1.mp3',110,'8A','PIONEER DJM-S11');
        """)
        let s=read()
        XCTAssertTrue(s.ok)
        XCTAssertEqual(s.decks[0].eventID,11)
        XCTAssertEqual(s.decks[0].markedPlayed,false)
        XCTAssertEqual(s.decks[0].device,"PIONEER DJM-S11")
        XCTAssertEqual(s.decks[1].eventID,12)
        XCTAssertEqual(s.lastLoaded,2)
        sql("UPDATE history_entry SET played=1 WHERE id=11;")
        XCTAssertEqual(read().decks[0].markedPlayed,true)
        sql("UPDATE history_entry SET end_time=1700000040 WHERE id=11;")
        XCTAssertFalse(read().decks[0].loaded)
    }
    func testReadonlyMissingFileDoesNotCreate() {
        let missing=path!.appendingPathExtension("missing")
        XCTAssertFalse(LiveDeckSQLite.read(url:missing,launchTime:launch,now:launch+1000).ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath:missing.path))
    }
}
