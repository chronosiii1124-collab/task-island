// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import SQLite3

// One serial work queue owns this connection. No raw event, path, title or login is persisted.
final class UsageDB {
    private var db:OpaquePointer?
    private var statements=[String:OpaquePointer]()
    private let encoder=JSONEncoder()
    private let decoder=JSONDecoder()
    init(_ path:String,readOnly:Bool=false) throws {
        let flags=(readOnly ? SQLITE_OPEN_READONLY:SQLITE_OPEN_READWRITE|SQLITE_OPEN_CREATE) | SQLITE_OPEN_NOFOLLOW
        guard sqlite3_open_v2(path,&db,flags,nil)==SQLITE_OK else{throw UsageError.database}
        sqlite3_busy_timeout(db,150)
        if !readOnly {
            try execute("PRAGMA journal_mode=WAL")
            try execute("PRAGMA synchronous=NORMAL")
            try execute("PRAGMA wal_autocheckpoint=200")
            try execute("PRAGMA cache_size=-2048")
            try execute("CREATE TABLE IF NOT EXISTS files(thread TEXT PRIMARY KEY, data BLOB NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS seen(thread TEXT, fingerprint TEXT, PRIMARY KEY(thread,fingerprint)) WITHOUT ROWID")
            try execute("CREATE TABLE IF NOT EXISTS turns(thread TEXT, turn TEXT, data BLOB NOT NULL, PRIMARY KEY(thread,turn)) WITHOUT ROWID")
            try execute("CREATE TABLE IF NOT EXISTS points(thread TEXT, fingerprint TEXT, at REAL, turn TEXT, data BLOB NOT NULL, PRIMARY KEY(thread,fingerprint)) WITHOUT ROWID")
            try execute("CREATE TABLE IF NOT EXISTS quotas(thread TEXT, at REAL, window TEXT, data BLOB NOT NULL, PRIMARY KEY(thread,at,window)) WITHOUT ROWID")
            try execute("CREATE INDEX IF NOT EXISTS usage_time ON points(thread,at)")
            try execute("CREATE TABLE IF NOT EXISTS usage_history(thread TEXT PRIMARY KEY, revision TEXT NOT NULL, data BLOB NOT NULL)")
            try execute("PRAGMA user_version=2")
        }
    }
    deinit {
        for s in statements.values {sqlite3_finalize(s)}
        sqlite3_close(db)
    }
    func has(_ table:String,_ field:String)->Bool {
        sqlite3_table_column_metadata(db,nil,table,field,nil,nil,nil,nil,nil)==SQLITE_OK
    }
    enum Value {case text(String),num(Double),blob(Data)}
    private func execute(_ sql:String,_ values:[Value]=[],_ read:(OpaquePointer)throws->Void={_ in}) throws {
        var handle=statements[sql]
        if handle==nil {
            guard sqlite3_prepare_v2(db,sql,-1,&handle,nil)==SQLITE_OK,let handle else{throw UsageError.database}
            statements[sql]=handle
        }
        guard let stmt=handle else{throw UsageError.database}
        defer {sqlite3_reset(stmt);sqlite3_clear_bindings(stmt)}
        let copy=unsafeBitCast(-1,to:sqlite3_destructor_type.self)
        for (index,value) in values.enumerated() {
            let i=Int32(index+1),result:Int32
            switch value {
            case .text(let s):result=sqlite3_bind_text(stmt,i,s,-1,copy)
            case .num(let n):result=sqlite3_bind_double(stmt,i,n)
            case .blob(let d):result=d.withUnsafeBytes{sqlite3_bind_blob(stmt,i,$0.baseAddress,Int32(d.count),copy)}
            }
            guard result==SQLITE_OK else{throw UsageError.database}
        }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:try read(stmt)
            case SQLITE_DONE:return
            default:throw UsageError.database
            }
        }
    }
    func rows(_ sql:String,_ args:[String],_ read:([String])->Void) throws {
        try execute(sql,args.map(Value.text)){ stmt in
            read((0..<sqlite3_column_count(stmt)).map{i in
                guard let ptr=sqlite3_column_text(stmt,i),sqlite3_column_bytes(stmt,i)<8192 else{return ""}
                return String(cString:ptr)
            })
        }
    }
    func transaction(_ write:()throws->Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {try write();try execute("COMMIT")}
        catch {try? execute("ROLLBACK");throw error}
    }
    func clear(_ thread:String)throws {
        for table in ["files","turns","seen","points","quotas","usage_history"] {
            try execute("DELETE FROM "+table+" WHERE thread=?",[.text(thread)])
        }
    }
    func new(_ thread:String,_ key:String)throws->Bool {
        try execute("INSERT OR IGNORE INTO seen VALUES(?,?)",[.text(thread),.text(key)])
        return sqlite3_changes(db)==1
    }
    func save(_ thread:String,cursor:UsageCursor,batch:UsageBatch)throws {
        for row in batch.turns.values {
            try execute("INSERT OR REPLACE INTO turns VALUES(?,?,?)",[.text(thread),.text(row.turn),.blob(try encoder.encode(row))])
        }
        for row in batch.points {
            try execute("INSERT OR IGNORE INTO points VALUES(?,?,?,?,?)",[.text(thread),.text(row.fingerprint),.num(row.at),.text(row.owner),.blob(try encoder.encode(row))])
        }
        for q in batch.quotas {
            try execute("INSERT OR IGNORE INTO quotas VALUES(?,?,?,?)",[.text(thread),.num(q.at),.text(q.id),.blob(try encoder.encode(q))])
        }
        try execute("INSERT OR REPLACE INTO files VALUES(?,?)",[.text(thread),.blob(try encoder.encode(cursor))])
    }
    private func each<T:Decodable>(_ type:T.Type,_ table:String,_ thread:String,_ read:(T)->Void)throws {
        let sort=table=="points" || table=="quotas" ? " ORDER BY at":""
        try execute("SELECT data FROM "+table+" WHERE thread=?"+sort,[.text(thread)]){stmt in
            guard let p=sqlite3_column_blob(stmt,0) else {throw UsageError.database}
            let d=Data(bytes:p,count:Int(sqlite3_column_bytes(stmt,0)))
            read(try self.decoder.decode(type,from:d))
        }
    }
    func detail(_ thread:String,_ turn:String)throws->[UsagePoint] {
        var points=[UsagePoint]()
        try execute("SELECT data FROM points WHERE thread=? AND turn=? ORDER BY at",[.text(thread),.text(turn)]){stmt in
            guard let p=sqlite3_column_blob(stmt,0) else{throw UsageError.database}
            let d=Data(bytes:p,count:Int(sqlite3_column_bytes(stmt,0)))
            points.append(try decoder.decode(UsagePoint.self,from:d))
        }
        return points
    }
    func recovered(_ thread:String,revision:String)throws->UsageRecovered? {
        var result:UsageRecovered?
        try execute("SELECT data FROM usage_history WHERE thread=? AND revision=?",[.text(thread),.text(revision)]) {stmt in
            guard let bytes=sqlite3_column_blob(stmt,0) else{return}
            let blob=Data(bytes:bytes,count:Int(sqlite3_column_bytes(stmt,0)))
            result=try? decoder.decode(UsageRecovered.self,from:blob)
        }
        return result
    }
    func remember(_ thread:String,revision:String,record:UsageRecovered)throws {
        // One committed row per logical session, never an intermediate part of a file.
        try execute("INSERT OR REPLACE INTO usage_history VALUES(?,?,?)",[.text(thread),.text(revision),.blob(try encoder.encode(record))])
    }
    func load(_ thread:String)throws->UsageStream {
        var s=UsageStream()
        try each(UsageCursor.self,"files",thread){s.cursor=$0}
        try each(UsageTurn.self,"turns",thread){s.turns[$0.turn]=$0}
        try each(UsagePoint.self,"points",thread){s.points.append($0)}
        try each(UsageQuota.self,"quotas",thread){s.quotas.append($0)}
        return s
    }
}

// Scope is applied in SQL before reading a path. No fallback to scanning ~/.codex.
struct UsageIndex {
    let home:URL
    var directory:URL {home.appendingPathComponent(".codex")}
    // This query only returns distinct working directories in the selected partition.
    // No filesystem enumeration, transcript search, or persisted list of discovered paths.
    func discover(_ config:UsageSettings,aliases:[UsageFolder])throws->[UsageFolder] {
        let file=directory.appendingPathComponent("state_5.sqlite")
        guard file.resolvingSymlinksInPath().path==file.path else{throw UsageError.index}
        let index=try UsageDB(file.path,readOnly:true)
        let linked=index.has("thread_spawn_edges","child_thread_id") ?
            " OR t.id IN (SELECT child_thread_id FROM thread_spawn_edges)" : ""
        let sql="""
          SELECT DISTINCT t.cwd FROM threads t WHERE substr(t.cwd,1,1)='/'
            AND (t.originator IN ('orca_desktop','Codex Desktop','codex_cli_rs','codex_vscode')\(linked))
            AND \(config.zone.discoveryPredicate)
          """
        let workspace=home.appendingPathComponent("Projects").path
        let entrance=workspace+"/Orca/项目入口"
        let broad:Set<String>=[home.path,workspace,workspace+"/Orca",entrance,workspace+"/idea","/","/Users","/Volumes"]
        let reserved=Set(config.reserved.flatMap{[$0.lowercased(),UsageFolder.canonical($0,home:home).lowercased()]})
        var found=Set<String>()
        try index.rows(sql,[]){r in
            let path=r[0]
            guard !broad.contains(path),!home.path.hasPrefix(path+"/"),config.zone.accepts(path),
                  !path.hasSuffix("/.."),!path.hasSuffix("/."),!path.hasSuffix("/"),
                  !path.unicodeScalars.contains(where:CharacterSet.controlCharacters.contains) else{return}
            found.insert(path)
        }
        // Explicit pins can classify a neutrally named directory into a business partition.
        let pins=Dictionary(aliases.map{($0.path,$0.project)},uniquingKeysWith:{first,_ in first})
        found.formUnion(pins.keys)
        var result=[UsageFolder](),names=[String:String]()
        func key(_ path:String)->String {UsageFolder.canonical(path,home:home)}
        var pinnedByKey=[String:String]()
        for f in aliases {pinnedByKey[key(f.path)]=f.project}
        for path in found.sorted() {
            let lower=path.lowercased(),canonicalLower=key(path).lowercased()
            guard !reserved.contains(where:{p in
                [lower,canonicalLower].contains{$0==p || $0.hasPrefix(p+"/") || p.hasPrefix($0+"/")}
            }) else{continue}
            let url=URL(fileURLWithPath:path,isDirectory:true)
            guard url.standardizedFileURL.path==path,url.resolvingSymlinksInPath().path==path else{continue}
            let canonical=key(path)
            let explicit=pins[path] ?? pinnedByKey[canonical]
            let name=explicit ?? (canonical==workspace+"/任务桌宠" ? "任务岛":url.lastPathComponent)
            guard config.zone.accepts("/"+name) else{continue}
            let safe=name.range(of:#"(?i)password|secret|sk-|cookie|api[_-]?key|密钥|密码|@|[a-z0-9_-]{24,}|[\u202A-\u202E\u2066-\u2069]"#,options:.regularExpression)==nil
            let base=safe && !name.isEmpty ? String(name.prefix(60)):"未命名项目"
            let identity=explicit.map{"alias:"+$0} ?? canonical
            var label=base
            if let prior=names[label],prior != identity {
                label=String(base.prefix(49))+" · "+String(usageFingerprint(identity).prefix(8))
            }
            names[label]=identity
            result.append(UsageFolder(path:path,project:label))
        }
        return result
    }
    func read(_ folders:[UsageFolder])throws->([UsageSource],Int) {
        guard !folders.isEmpty else{return ([],0)}
        let file=directory.appendingPathComponent("state_5.sqlite")
        guard file.resolvingSymlinksInPath().path==file.path else{throw UsageError.index}
        let index=try UsageDB(file.path,readOnly:true)
        let hasEdges=index.has("thread_spawn_edges","parent_thread_id") && index.has("thread_spawn_edges","child_thread_id")
        let account=index.has("threads","creator_account_id") ? "t.creator_account_id":"NULL"
        let counter=index.has("threads","tokens_used") ? "t.tokens_used":"NULL"
        // An Orca prefix is not a validated name. Reject oversized or NUL-containing names
        // here, before the bounded SQLite reader or the 56-character display abbreviation.
        let name=index.has("threads","name") ? """
          CASE WHEN t.originator='orca_desktop' THEN
            CASE WHEN typeof(t.name)='text' AND length(t.name)<=120 AND instr(t.name,char(0))=0 THEN t.name END
          ELSE substr(t.name,1,90) END
          """:"NULL"
        let join=hasEdges ? "LEFT JOIN thread_spawn_edges e ON e.child_thread_id=t.id":""
        let parent=hasEdges ? "e.parent_thread_id":"NULL"
        // Bind a single JSON array to avoid SQLite's bind-variable limit on large indexes.
        let allowed=String(decoding:try JSONEncoder().encode(folders.map(\.path)),as:UTF8.self)
        let sql="""
          SELECT t.id,t.rollout_path,t.cwd,t.originator,t.thread_source,\(parent),\(account),\(name),\(counter)
          FROM threads t \(join) WHERE t.cwd IN (SELECT value FROM json_each(?))
          AND (t.originator IN ('orca_desktop','Codex Desktop','codex_cli_rs','codex_vscode') OR \(parent) IS NOT NULL)
          ORDER BY t.updated_at DESC
          """
        var sources=[UsageSource](),invalid=0
        let byPath=Dictionary(folders.map{($0.path,$0)},uniquingKeysWith:{a,_ in a})
        var fingerprints=[String:String]()
        try index.rows(sql,[allowed]){r in
            guard let tid=usageUUID(r[0]),let folder=byPath[r[2]],r[1].hasPrefix("/") else {invalid+=1;return}
            let url=URL(fileURLWithPath:r[1])
            let leaf=url.lastPathComponent.lowercased()
            let filename=leaf.hasSuffix(".jsonl.zst") ? String(leaf.dropLast(4)):leaf
            let suffix="-"+tid
            guard ["sessions","archived_sessions"].contains(where:{url.path.hasPrefix(directory.path+"/"+$0+"/")}),
                  url.standardizedFileURL.path==r[1],filename.hasPrefix("rollout-"),filename.hasSuffix(".jsonl") else{invalid+=1;return}
            let base=String(filename.dropLast(6))
            let pair=base.split(separator:"_",maxSplits:1,omittingEmptySubsequences:false)
            guard pair[0].hasSuffix(suffix), pair.count==1 || usageUUID(String(pair[1])) != nil else{invalid+=1;return}
            // A closed Codex conversation may be compressed without updating its
            // rollout_path. Only accept the exact adjacent file, with the verified UUID.
            var log=url
            if leaf==filename {
                var st=stat()
                if lstat(url.path,&st) != 0 && errno==ENOENT {
                    let compressed=url.appendingPathExtension("zst")
                    if lstat(compressed.path,&st)==0 {log=compressed}
                }
            }
            let parent=usageUUID(r[5])
            let account:String
            if r[6].isEmpty {account="unverified-"+tid}
            else if let known=fingerprints[r[6]] {account=known}
            else {account=usageFingerprint("island-usage-v1/"+r[6]);fingerprints[r[6]]=account}
            let invalidOrca=r[3]=="orca_desktop" && r[7].range(of:#"[\p{Cc}\p{Cf}\p{Zl}\p{Zp}/\\:@%?#]|\d{7,}|令牌|验证码"#,options:.regularExpression) != nil
            let title=(!invalidOrca && r[7].range(of:#"(?i)password|secret|sk-|cookie|token|key|密钥|密码|https?://|[a-z0-9_-]{16,}|[\r\n]"#,options:.regularExpression)==nil) ? String(r[7].prefix(56)):""
            sources.append(UsageSource(thread:tid,folder:folder.id,project:folder.project,provider:r[3]=="orca_desktop" ? "Orca":"Codex",
                                      account:account,path:log,child:parent != nil || r[4].lowercased().contains("agent"),parentThread:parent,folderPath:folder.path,indexedTotal:Int(r[8]),title:title))
        }
        return (sources,invalid)
    }
}
