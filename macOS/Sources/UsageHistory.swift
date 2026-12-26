// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

enum UsageRecoveryKind:String,Codable {
    case prefix="历史分段", branch="独立旧分支", parent="找回的主会话"
}

// Separate from the live file cursor. A rewind must not carry the previous
// branch's counters into the first new request.
struct UsageRecovered:Codable {
    let kind:UsageRecoveryKind
    let files:Int
    let turns:[UsageTurn]
    let points:[UsagePoint]
    let quotas:[UsageQuota]
    let amount:UsageCount
    let compactions:Int
}
struct UsageAudit {
    var segments=0, recoveredTurns=0, prefixes=0, branches=0, parents=0
    var prefixTokens=0, branchTokens=0, parentTokens=0
    var verified=0, indexed=0, indexDifferences=0, ledgerDifferences=0
    var inherited=0, historyIssues=0, unknownBase=0, unresolvedTokens=0
    var linked=0, skippedCopies=0, isolatedEnds=0
    var recoveredTokens:Int {prefixTokens+branchTokens+parentTokens}
    var needsReview:Bool {historyIssues>0 || indexDifferences>0 || ledgerDifferences>0 || unknownBase>0}
    mutating func include(_ r:UsageRecovered) {
        recoveredTurns+=r.turns.count;segments+=r.files
        switch r.kind {
        case .prefix:prefixes+=r.files;prefixTokens+=r.amount.total
        case .branch:branches+=r.files;branchTokens+=r.amount.total
        case .parent:parents+=1;parentTokens+=r.amount.total
        }
    }
}
private extension UsageCount {
    func compatible(_ other:UsageCount)->Bool {
        input==other.input && output==other.output && total==other.total &&
        (cached==nil || other.cached==nil || cached==other.cached) &&
        (reasoning==nil || other.reasoning==nil || reasoning==other.reasoning)
    }
}
extension UsageStream {
    var amount:UsageCount {points.reduce(UsageCount()){$0+$1.count}}
    // Support build 50 cursors without rewriting the original database. Only a
    // single unambiguous baseline may be derived, never a missing middle span.
    func baseline(_ sum:UsageCount)->UsageCount? {
        guard cursor.segment==0,cursor.discarded==1 else{return nil}
        if let initial=cursor.initialCarry ?? cursor.inheritedBaseline {return initial}
        guard cursor.anomalies==0,let previous=cursor.previous else{return nil}
        return previous.minus(sum)
    }
}

private struct HistoryFile {
    let url:URL,inode:UInt64,device:dev_t,size:UInt64,mtime:Double
    static func checked(_ url:URL)throws->Self {
        var st=stat()
        guard url.standardizedFileURL.path==url.path,url.resolvingSymlinksInPath().path==url.path,
              lstat(url.path,&st)==0,st.st_mode & S_IFMT==S_IFREG,st.st_nlink==1,st.st_size>0 else {throw UsageError.invalidFile}
        return Self(url:url,inode:UInt64(st.st_ino),device:st.st_dev,size:UInt64(st.st_size),mtime:time(st))
    }
    private static func time(_ s:stat)->Double {Double(s.st_mtimespec.tv_sec)+Double(s.st_mtimespec.tv_nsec)*1e-9}
    var key:String {"\(url.path):\(device):\(inode):\(size):\(mtime)"}
    func open()throws->FileHandle {
        let fd=Darwin.open(url.path,O_RDONLY|O_NONBLOCK|O_NOFOLLOW|O_CLOEXEC)
        guard fd>=0 else{throw UsageError.invalidFile}
        let f=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        do {try verify(f)} catch {try? f.close();throw error}
        return f
    }
    func verify(_ f:FileHandle)throws {
        var st=stat()
        guard fstat(f.fileDescriptor,&st)==0,st.st_mode & S_IFMT==S_IFREG,st.st_nlink==1,
              st.st_dev==device,UInt64(st.st_ino)==inode,UInt64(st.st_size)==size,Self.time(st)==mtime,
              url.resolvingSymlinksInPath().path==url.path else {throw UsageError.invalidFile}
    }
    func decoder(_ source:UsageSource)throws->UsageArchive? {
        guard url.pathExtension=="zst" else{return nil}
        return try UsageArchive(source,size:size,inode:inode,modified:mtime)
    }
    func header(_ source:UsageSource)throws->HistoryHeader {
        let f=try open()
        defer {try? f.close()}
        var buffer=Data()
        let decoder=try decoder(source)
        while buffer.count<2*1024*1024 {
            let start=buffer.count
            if let decoder {
                _=try decoder.read(f,maximum:65536,cancellation:{false}){buffer.append($0)}
            } else if let more=try f.read(upToCount:65536) {buffer.append(more)}
            if let end=buffer[start...].firstIndex(of:10) {
                return try HistoryHeader(Data(buffer.prefix(end)),source:source)
            }
            if start==buffer.count {break}
        }
        throw UsageError.invalidFile
    }
}

// Decoding a projection avoids retaining instructions, tool output, names or account identifiers.
private struct HistoryHeader {
    struct Base:Decodable {
        let thread_id:String,end_ordinal_exclusive:Int,end_byte_offset:UInt64
    }
    private struct Meta:Decodable {
        struct Body:Decodable {
            let id:String,cwd:String,creator_account_id:String
            let history_base:Base?
            let thread_source:String?
            let parent_thread_id:String?
        }
        let type:String,timestamp:String,ordinal:Int?
        let payload:Body
    }
    let date:Double,ordinal:Int,base:Base?,parent:String?,user:Bool
    init(_ data:Data,source:UsageSource)throws {
        let row=try JSONDecoder().decode(Meta.self,from:data),p=row.payload
        let iso=ISO8601DateFormatter()
        iso.formatOptions=[.withInternetDateTime,.withFractionalSeconds]
        guard row.type=="session_meta",usageUUID(p.id)==source.thread,
              !source.folderPath.isEmpty,source.folderPath==p.cwd,!p.creator_account_id.isEmpty,
              usageFingerprint("island-usage-v1/"+p.creator_account_id)==source.account,
              let when=iso.date(from:row.timestamp) ?? ISO8601DateFormatter().date(from:row.timestamp)
              else{throw UsageError.invalidScope}
        date=when.timeIntervalSince1970;ordinal=row.ordinal ?? 0
        base=p.history_base;parent=usageUUID(p.parent_thread_id)
        user=p.thread_source=="user" && p.parent_thread_id==nil
        if let b=base {
            guard usageUUID(b.thread_id)==source.thread,b.end_ordinal_exclusive==ordinal,ordinal>0,
                  b.end_byte_offset>0 else{throw UsageError.invalidFile}
        } else if ordinal != 0 {throw UsageError.invalidFile}
    }
}
private struct HistoryPart {
    let file:HistoryFile,header:HistoryHeader,cut:HistoryHeader.Base?
}
private struct HistoryPlan {
    let source:UsageSource,kind:UsageRecoveryKind,parts:[HistoryPart],limit:Double
    let expected:UsageCount?,revision:String
    let required:Set<String>
    func accepts(_ row:UsageRecovered)->Bool {
        guard kind==row.kind,parts.count==row.files,!row.turns.isEmpty,
              row.turns.allSatisfy({$0.thread==source.thread && $0.start<=($0.end ?? 0) && ($0.end ?? .infinity)<=limit}),
              row.quotas.allSatisfy({$0.account==source.account && $0.at<=limit}),
              row.amount==row.points.reduce(UsageCount(),{$0+$1.count}),
              expected?.compatible(row.amount) ?? true else{return false}
        let ids=Set(row.turns.map(\.turn))
        guard ids.count==row.turns.count,required.isSubset(of:ids),
              row.points.allSatisfy({ids.contains($0.owner) && $0.at<=limit}) else{return false}
        return true
    }
}


private final class HistoryReader {
    let plan:HistoryPlan
    private let adapter:UsageAdapter
    private var part=0,ordinal=0
    private var offset:UInt64=0,position:UInt64=0
    private var pending=Data(),decoder:UsageArchive?
    private var seen=Set<String>()
    private var cursor=UsageCursor(),batch=UsageBatch()
    private var confirmed=Set<String>(),excluded=Set<String>()
    private var outside=false
    private struct Context:Decodable {
        struct Body:Decodable {let cwd:String?,turn_id:String?}
        let payload:Body
    }
    private func event(_ line:Data,heading:String)throws {
        if heading.contains(#""turn_context""#) {
            let context=try JSONDecoder().decode(Context.self,from:line).payload
            if let k=usageUUID(context.turn_id) {
                if context.cwd==plan.source.folderPath {confirmed.insert(k)}
                else if context.cwd != nil {excluded.insert(k)}
            }
        }
        if heading.contains(#""token_count""#) {
            let owner=cursor.active.values.first?.turn
            if plan.kind == .parent {
                if let owner,confirmed.contains(owner),!excluded.contains(owner) {
                    // If the project resumes after a different workspace, only
                    // its own first last_token_usage can establish a new baseline.
                    if outside {cursor.previous=nil;outside=false}
                } else {
                    outside=true;return
                }
            } else if let owner,excluded.contains(owner) {throw UsageError.invalidScope}
        }
        let skipped=cursor.discarded
        try adapter.accept(line,source:plan.source,cursor:&cursor,output:&batch){self.seen.insert($0).inserted}
        if plan.kind == .parent && cursor.discarded>skipped {
            cursor.discarded=skipped
        }
    }
    private static let counter=try! NSRegularExpression(pattern:#"^\s*\{\s*"timestamp"\s*:\s*"[^"]+"\s*,\s*"ordinal"\s*:\s*([0-9]+)\s*,"#)
    init(_ plan:HistoryPlan,adapter:UsageAdapter){self.plan=plan;self.adapter=adapter}
    private func accept(_ bytes:Data,cut:HistoryHeader.Base?,cancellation:()->Bool)throws {
        var p=0
        while p<bytes.count {
            if let cut,ordinal>=cut.end_ordinal_exclusive {return}
            if cancellation() {throw UsageError.interrupted}
            let end=bytes[p...].firstIndex(of:10) ?? bytes.count
            let length=end-p
            pending.append(bytes[p..<end].prefix(max(0,131073-pending.count)))
            offset+=UInt64(length)
            if end<bytes.count {
                offset+=1
                let heading=String(decoding:pending.prefix(210),as:UTF8.self)
                guard let match=Self.counter.firstMatch(in:heading,range:NSRange(heading.startIndex...,in:heading)),
                      let part=Range(match.range(at:1),in:heading),Int(heading[part])==ordinal else {throw UsageError.invalidFile}
                if heading.contains(#""event_msg""#) || heading.contains(#""turn_context""#) || heading.contains(#""compacted""#) {
                    try event(pending.count>131072 ? Data(pending.prefix(1400)):pending,heading:heading)
                }
                ordinal+=1
                if let cut,ordinal==cut.end_ordinal_exclusive,offset != cut.end_byte_offset {throw UsageError.invalidFile}
                pending.removeAll(keepingCapacity:true)
            }
            p=end+1
        }
    }
    // Read at most the current slice. Validate the entire compressed frame even
    // when its abandoned tail is outside the authoritative history boundary.
    func step(maximum:Int,cancellation:()->Bool)throws->(Int,UsageRecovered?) {
        let item=plan.parts[part],file=item.file,f=try item.file.open()
        defer{try? f.close()}
        if position==0 && decoder==nil {
            guard ordinal==item.header.ordinal else {throw UsageError.invalidFile}
            decoder=try file.decoder(plan.source)
        }
        var bytes=0
        let finished:Bool
        if let decoder {
            bytes=try decoder.read(f,maximum:maximum,cancellation:cancellation){data in
                try accept(data,cut:item.cut,cancellation:cancellation)
            }
            finished=decoder.done
        } else {
            try f.seek(toOffset:position)
            while bytes<maximum && position<file.size {
                guard let data=try f.read(upToCount:min(131072,maximum-bytes,Int(file.size-position))),!data.isEmpty else{throw UsageError.invalidFile}
                try accept(data,cut:item.cut,cancellation:cancellation)
                bytes+=data.count;position+=UInt64(data.count)
            }
            finished=position==file.size
        }
        try file.verify(f)
        if !finished {return (bytes,nil)}
        guard pending.isEmpty else{throw UsageError.invalidFile}
        if let cut=item.cut {
            guard ordinal==cut.end_ordinal_exclusive,offset==cut.end_byte_offset else {throw UsageError.invalidFile}
        }
        part+=1;position=0;offset=0;decoder=nil
        guard part==plan.parts.count else{return (bytes,nil)}
        guard cursor.active.isEmpty,cursor.segment==0,cursor.anomalies==0,cursor.discarded==0,
              let total=cursor.previous,total.total>0 else{throw UsageError.invalidFile}
        var amount=total
        if plan.kind == .parent {
            guard confirmed.isDisjoint(with:excluded) else{throw UsageError.invalidScope}
            batch.turns=batch.turns.filter{confirmed.contains($0.key)}
            guard batch.points.allSatisfy({confirmed.contains($0.owner)}) else{throw UsageError.invalidScope}
            amount=batch.points.reduce(UsageCount()){$0+$1.count}
        } else if !excluded.isEmpty {throw UsageError.invalidScope}
        let result=UsageRecovered(kind:plan.kind,files:plan.parts.count,turns:Array(batch.turns.values),
            points:batch.points,quotas:batch.quotas,amount:amount,compactions:cursor.compactions)
        guard plan.accepts(result) else {throw UsageError.invalidFile}
        return (bytes,result)
    }
}

private extension UsageSource {
    func parentSource(_ tid:String,url:URL)->UsageSource {
        UsageSource(thread:tid,folder:folder,project:project,provider:provider,account:account,
                    path:url,child:false,parentThread:nil,folderPath:folderPath)
    }
}
private struct HistoryCatalog {
    private var paths=[String:[String:URL]]()
    private var blocked=Set<String>()
    // Examine file names only in Codex's dated rollout directories. Open only
    // exact scoped UUIDs; never infer parents from names, folders or timestamps.
    init(home:URL,ids:Set<String>,cancel:()->Bool)throws {
        guard !ids.isEmpty else{return}
        let fm=FileManager.default
        func walk(_ url:URL,_ depth:Int)throws {
            if cancel(){throw UsageError.interrupted}
            guard url.resolvingSymlinksInPath().path==url.path else{return}
            guard let list=try? fm.contentsOfDirectory(atPath:url.path) else{return}
            for name in list {
                if name.utf8.count==(depth==0 ? 4:2),depth<3,name.utf8.allSatisfy({$0>=48 && $0<=57}) {
                    try walk(url.appendingPathComponent(name,isDirectory:true),depth+1)
                } else if name.hasPrefix("rollout-"),name.hasSuffix(".jsonl") || name.hasSuffix(".jsonl.zst") {
                    let plain=name.hasSuffix(".zst") ? String(name.dropLast(4)):name
                    let pieces=plain.dropLast(6).split(separator:"_",maxSplits:1,omittingEmptySubsequences:false)
                    guard pieces[0].count>37 else{continue}
                    let id=pieces[0].suffix(36).lowercased()
                    guard ids.contains(id),pieces[0].dropLast(36).last=="-",
                          pieces.count==1 || usageUUID(String(pieces[1])) != nil else {continue}
                    let file=url.appendingPathComponent(name)
                    let key=url.appendingPathComponent(plain).path
                    if paths[id]?[key]==nil || plain==name {paths[id,default:[:]][key]=file}
                    if (paths[id]?.count ?? 0)>32 {blocked.insert(id);paths[id]=nil}
                }
            }
        }
        for root in ["sessions","archived_sessions"] {
            try walk(home.appendingPathComponent(".codex/"+root,isDirectory:true),0)
        }
    }
    func files(_ id:String,apartFrom active:URL?=nil)throws->[HistoryFile] {
        guard !blocked.contains(id) else{throw UsageError.invalidFile}
        let key=active.map{$0.pathExtension=="zst" ? $0.deletingPathExtension().path:$0.path}
        return try (paths[id] ?? [:]).filter{$0.key != key}.map{try HistoryFile.checked($0.value)}
    }
}


// One queue-local resolver. No separate process and no unbounded recurring scan.
// The cache key includes all validated file identities and the active branch head.
final class UsageHistory {
    private struct Ancestor {
        let source:UsageSource
        var turns:Set<String>
        var indexedPath:String?
    }
    private var queue=[HistoryPlan]()
    private var reader:HistoryReader?
    private var restored=[String:(UsageSource,UsageRecovered)]()
    private var bad=Set<String>()
    private var lastCheck=0.0
    private var known=Set<String>()
    var pending:Bool {reader != nil || !queue.isEmpty}
    func due(_ now:Double)->Bool {lastCheck==0 || now<lastCheck || now-lastCheck>=600}
    private(set) var changed=false
    func consumeChange()->Bool {defer{changed=false};return changed}
    private func install(_ plan:HistoryPlan,_ record:UsageRecovered) {
        restored[plan.source.thread]=(plan.source,record)
        changed=true
    }
    private func enqueue(_ plan:HistoryPlan,db:UsageDB)throws {
        if let cached=try db.recovered(plan.source.thread,revision:plan.revision),plan.accepts(cached) {
            install(plan,cached)
        } else {
            queue.append(plan)
        }
    }
    private func revision(_ source:UsageSource,_ files:[HistoryFile],_ extra:String)->String {
        usageFingerprint("history-v1|"+source.identity+"|"+files.map(\.key).joined(separator:"|")+"|"+extra)
    }
    private func previous(_ item:UsageSession,_ catalog:HistoryCatalog,db:UsageDB)throws {
        let current=item.source
        let older=try catalog.files(current.thread,apartFrom:current.path)
        let file=try HistoryFile.checked(current.path)
        let header=try file.header(current)
        guard header.user else {throw UsageError.invalidScope}
        if older.isEmpty {
            if header.base != nil {throw UsageError.invalidFile}
            return
        }
        let history=try older.map{($0,try $0.header(current))}.sorted{$0.1.date<$1.1.date}
        let kind:UsageRecoveryKind=header.base == nil ? .branch:.prefix
        let carry=item.stream.baseline(item.stream.amount)
        if kind == .prefix {
            guard let carry,carry.total>0 else{throw UsageError.invalidFile}
        } else {
            guard history.count==1,carry==nil else{throw UsageError.invalidFile}
        }
        var parts=[HistoryPart]()
        for (i,pair) in history.enumerated() {
            let (f,h)=pair,next=i+1<history.count ? history[i+1].1:header
            guard h.user,h.date<next.date,(i==0 ? h.base==nil : h.base != nil),
                  kind == .branch || (next.base != nil && next.ordinal>h.ordinal) else{throw UsageError.invalidFile}
            parts.append(HistoryPart(file:f,header:h,cut:next.base))
        }
        let key=revision(current,parts.map(\.file),"\(header.date)|\(header.ordinal)|\(header.base?.end_byte_offset ?? 0)|\(file.inode)|\(item.stream.cursor.head)")
        let plan=HistoryPlan(source:current,kind:kind,parts:parts,limit:header.date,expected:carry,revision:key,required:[])
        try enqueue(plan,db:db)
    }
    private func parent(_ id:String,_ candidate:Ancestor,_ catalog:HistoryCatalog,db:UsageDB)throws {
        let candidates=try catalog.files(id)
        guard candidates.count==1,let file=candidates.first else{throw UsageError.invalidFile}
        if let expected=candidate.indexedPath,expected != file.url.path && expected+".zst" != file.url.path {
            throw UsageError.invalidScope
        }
        let source=candidate.source.parentSource(id,url:file.url)
        let header=try file.header(source)
        guard header.user,header.base==nil else{throw UsageError.invalidFile}
        let key=revision(source,[file],candidate.turns.sorted().joined(separator:","))
        let plan=HistoryPlan(source:source,kind:.parent,parts:[HistoryPart(file:file,header:header,cut:nil)],
                             limit:4102444800,expected:nil,revision:key,required:candidate.turns)
        try enqueue(plan,db:db)
    }
    // Unindexed parents are allowed only by an exact session_meta parent ID, the
    // same account + exact cwd, and an actual match for every requested root ID.
    private func ancestors(_ streams:[String:UsageSession],home:URL,cancel:()->Bool)throws->[String:Ancestor] {
        var result=[String:Ancestor](),conflicts=Set<String>()
        let all=Set(streams.values.flatMap{$0.stream.turns.keys})
        for session in streams.values {
            if cancel(){throw UsageError.interrupted}
            let source=session.source
            guard source.child || session.stream.cursor.inherited else {continue}
            let roots=Set(session.stream.turns.values.compactMap{r -> String? in
                guard let v=r.root,v != r.turn,!all.contains(v) else{return nil};return v
            })
            guard !roots.isEmpty,!source.folderPath.isEmpty,
                  let header=try? HistoryFile.checked(source.path).header(source),
                  !header.user,let id=header.parent,streams[id]==nil else{continue}
            if let old=result[id] {
                guard old.source.account==source.account && old.source.folder==source.folder else{conflicts.insert(id);continue}
                result[id]?.turns.formUnion(roots)
            } else {result[id]=Ancestor(source:source,turns:roots)}
        }
        for id in conflicts {result[id]=nil}
        guard !result.isEmpty else{return result}
        let index=home.appendingPathComponent(".codex/state_5.sqlite")
        guard index.resolvingSymlinksInPath().path==index.path else{throw UsageError.invalidFile}
        let scoped=try UsageDB(index.path,readOnly:true)
        let ids=String(decoding:try JSONEncoder().encode(Array(result.keys)),as:UTF8.self)
        // A broad workspace can become the current cwd of an earlier exact project.
        // Only an explicit child reference can nominate such a parent. Recheck
        // its original metadata and every turn. All other out-of-scope rows stay out.
        let shared=home.appendingPathComponent("Projects").path
        try scoped.rows("""
            SELECT ids.value,CASE WHEN t.cwd=? AND t.originator IN ('orca_desktop','Codex Desktop','codex_cli_rs','codex_vscode')
                THEN t.rollout_path ELSE NULL END FROM json_each(?) AS ids JOIN threads t ON t.id=ids.value
            """,[shared,ids]) {r in
            if r[1].isEmpty {result[r[0]]=nil} else {result[r[0]]?.indexedPath=r[1]}
        }
        return result
    }

    func prepare(_ streams:[String:UsageSession],db:UsageDB,home:URL,now:Double,force:Bool,cancel:()->Bool)throws {
        let eligible=streams.values.filter{!$0.source.child && !$0.stream.cursor.inherited &&
            ($0.source.segmented || $0.stream.cursor.initialCarry != nil || $0.stream.cursor.discarded>0)}
        let ids=Set(eligible.map{$0.source.thread})
        let identity=Set(streams.values.map{item in
            let s=item.source
            let c=item.stream.cursor
            return [s.thread,s.path.path,s.account,s.folder,s.project,String(c.inode),c.head,
                    String(ids.contains(s.thread))].joined(separator:"|")
        })
        if identity==known && (pending || (!force && !due(now))) {return}
        let candidates=try ancestors(streams,home:home,cancel:cancel)
        let catalog=try HistoryCatalog(home:home,ids:ids.union(candidates.keys),cancel:cancel)
        changed = !restored.isEmpty || !bad.isEmpty
        queue=[];reader=nil;bad=[];restored=[:]
        for item in eligible {
            if cancel(){throw UsageError.interrupted}
            do {try previous(item,catalog,db:db)}
            catch {bad.insert(item.source.thread)}
        }
        for (id,candidate) in candidates {
            if cancel(){throw UsageError.interrupted}
            do {try parent(id,candidate,catalog,db:db)}
            catch {bad.insert(id)}
        }
        changed = changed || !bad.isEmpty || identity != known
        lastCheck=now;known=identity
    }
    func step(_ db:UsageDB,adapter:UsageAdapter,budget:Int,cancel:()->Bool)throws->Int {
        guard budget>0 else{return 0}
        if reader==nil,!queue.isEmpty {reader=HistoryReader(queue.removeFirst(),adapter:adapter)}
        guard let reader else{return 0}
        let id=reader.plan.source.thread
        do {
            let (count,done)=try reader.step(maximum:min(budget,4*1024*1024),cancellation:cancel)
            if let value=done {
                if cancel(){throw UsageError.interrupted}
                try db.remember(id,revision:reader.plan.revision,record:value)
                install(reader.plan,value);self.reader=nil
            }
            return count
        } catch UsageError.interrupted {
            self.reader=nil;known=[];throw UsageError.interrupted
        } catch {
            bad.insert(id);changed=true;self.reader=nil;return 0
        }
    }


    func assemble(_ live:[String:UsageSession],now:Double,checking:Bool)->UsageSnapshot {
        var merged=live,audit=UsageAudit(),kinds=[String:UsageRecoveryKind]()
        var verifiedPrefixes=Set<String>()
        for (id,pair) in restored.sorted(by:{$0.key<$1.key}) {
            let (source,row)=pair
            if row.kind == .parent {
                guard live[id]==nil else {continue}
            } else {
                guard let current=live[id],current.source.identity==source.identity else{continue}
            }
            // Equal timestamps and counters in unrelated concurrent chats are
            // legitimate. Only compare the same thread here, then let assembly
            // check shared lineage using the root-turn identifier.
            let used=Set(live[id]?.stream.points.map(\.fingerprint) ?? [])
            guard row.turns.allSatisfy({live[id]?.stream.turns[$0.turn]==nil}),
                  row.points.allSatisfy({!used.contains($0.fingerprint)}) else{audit.historyIssues+=1;continue}
            var group=merged[id] ?? UsageSession(source:source,stream:UsageStream())
            if row.kind == .prefix {
                guard let offset=group.stream.baseline(group.stream.amount),offset.compatible(row.amount) else {
                    audit.historyIssues+=1;continue
                }
                verifiedPrefixes.insert(id)
                group.stream.cursor.discarded=max(0,group.stream.cursor.discarded-1)
                if let n=group.stream.points.firstIndex(where:{$0.quality=="last"}) {
                    group.stream.points[n].quality="interval"
                }
            }
            for turn in row.turns {
                group.stream.turns[turn.turn]=turn;kinds[turn.id]=row.kind
            }
            group.stream.points.insert(contentsOf:row.points,at:0)
            group.stream.quotas.insert(contentsOf:row.quotas,at:0)
            group.stream.cursor.compactions+=row.compactions
            merged[id]=group;audit.include(row)
        }
        audit.historyIssues+=bad.count
        for (id,s) in live {
            let c=s.stream.cursor
            audit.isolatedEnds+=c.forkEnds ?? 0
            let observed=c.previous ?? UsageCount()
            if let expected=s.source.indexedTotal {
                audit.indexed+=1
                if expected==observed.total {audit.verified+=1}
                else {audit.indexDifferences+=1}
            }
            var sum=s.stream.amount
            if verifiedPrefixes.contains(id),let row=restored[id]?.1 {sum=sum+row.amount}
            else if let base=s.stream.baseline(sum),base.total>0 {
                if c.inheritedBaseline != nil || (c.inherited && c.initialCarry==nil && !s.stream.points.contains(where:{$0.quality=="last"})) {
                    audit.inherited+=base.total;sum=sum+base
                } else if !checking {audit.unknownBase+=base.total}
            }
            if c.segment != 0 || !observed.compatible(sum) {audit.ledgerDifferences+=1}
        }
        var view=UsageSnapshot.assemble(merged,now:now)
        for (id,kind) in kinds {view.tasks[id]?.recovery=kind}
        audit.skippedCopies=view.audit.skippedCopies
        for item in view.tasks.values where item.child {
            if item.link != nil {audit.linked+=1}
            else {audit.unresolvedTokens+=item.own.total}
        }
        view.audit=audit
        return view
    }
}

