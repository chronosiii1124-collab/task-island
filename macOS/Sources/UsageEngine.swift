// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import CryptoKit

struct UsageScan {
    var report:UsageSnapshot?
    var watches=[URL]()
    var bytes=0
    var pending=false
}
final class UsageEngine {
    let home:URL
    let storage:URL
    private let adapter:UsageAdapter
    private var database:UsageDB?
    private var archive:UsageArchive?
    private var history=UsageHistory()
    private var scope:[UsageFolder]=[]
    private var automatic=false
    private var reserved=[String]()
    private(set) var folders=[UsageFolder]()
    private var projectNames=[String]()
    private var zone:UsageZone?
    private var streams=[String:UsageSession]()
    private var entries=[UsageSource]()
    private var checked=0.0
    private var invalid=0
    private var round=0
    private var lastBad=Set<String>()
    private var incomplete=false
    private var failed=Set<String>()
    private var loading=Set<String>()
    private var dirty=false
    private var linked=Set<String>()
    private var lastFold=[String:Double]()
    func detail(_ row:UsageTask)throws->[UsagePoint] {
        guard let db=database,streams[row.turn.thread]?.stream.turns[row.turn.turn] != nil else{return []}
        return try db.detail(row.turn.thread,row.turn.turn)
    }

    init(home:URL=FileManager.default.homeDirectoryForCurrentUser,storage:URL?=nil,adapter:UsageAdapter=CodexUsageAdapter()) {
        self.home=home
        self.storage=storage ?? home.appendingPathComponent("Library/Application Support/TaskIsland/Usage")
        self.adapter=adapter
    }
    func stop() {
        history=UsageHistory()
        archive=nil;database=nil;streams.removeAll();scope=[];entries=[];zone=nil;lastFold=[:];linked=[]
        automatic=false;reserved=[];folders=[];projectNames=[]
        checked=0;invalid=0;round=0;lastBad=[];incomplete=false;failed=[];loading=[];dirty=false
    }
    func location(_ area:UsageZone)->URL {storage.appendingPathComponent(area.rawValue+".sqlite")}
    func erase(_ area:UsageZone)throws {
        stop()
        guard storage.resolvingSymlinksInPath().path==storage.path else{throw UsageError.invalidFile}
        for ext in ["","-wal","-shm","-journal"] {
            let p=location(area).path+ext
            if FileManager.default.fileExists(atPath:p) {try FileManager.default.removeItem(atPath:p)}
        }
    }
    private func open(_ area:UsageZone)throws->UsageDB {
        try FileManager.default.createDirectory(at:storage,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        guard storage.resolvingSymlinksInPath().path==storage.path else{throw UsageError.invalidFile}
        let url=location(area)
        guard url.resolvingSymlinksInPath().path==url.path else{throw UsageError.invalidFile}
        // SQLite inherits the main file's mode when creating its WAL and shared memory.
        // Give the file its private mode before the first connection creates the sidecars.
        let fd=Darwin.open(url.path,O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW | O_CLOEXEC,0o600)
        if fd>=0 {Darwin.close(fd)}
        else if errno != EEXIST {throw UsageError.database}
        var file=stat()
        guard lstat(url.path,&file)==0,file.st_mode & S_IFMT==S_IFREG,file.st_nlink==1 else{throw UsageError.invalidFile}
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:url.path)
        let db=try UsageDB(url.path)
        return db
    }
    // Host calls from a utility queue. Bound both the history pass and per-file work.
    func scan(_ config:UsageSettings,now:Double=Date().timeIntervalSince1970,force:Bool=false,checkIndex:Bool=false,
              budget:Int=12*1024*1024, cancellation:()->Bool={false})throws->UsageScan {
        guard config.enabled else {stop();return UsageScan()}
        let mapped=config.checked(home:home)
        guard config.automatic || mapped.count==config.folders.count else{throw UsageError.invalidScope}
        if config.zone != zone || mapped != scope || config.automatic != automatic || config.reserved != reserved {
            stop()
            scope=mapped;zone=config.zone;automatic=config.automatic;reserved=config.reserved;dirty=true
        }
        if !automatic && mapped.isEmpty {return UsageScan(report:UsageSnapshot(updated:now))}
        if database==nil {database=try open(config.zone)}
        guard let db=database else{throw UsageError.database}
        if force || checkIndex || checked==0 || now<checked || now-checked>=12 {
            let index=UsageIndex(home:home)
            let permitted=automatic ? try index.discover(config,aliases:mapped):mapped
            if cancellation(){throw UsageError.interrupted}
            let items=try index.read(permitted)
            folders=permitted
            if entries != items.0 || invalid != items.1 {
                dirty=true
                projectNames=Set(items.0.map(\.project)).sorted()
                // Keep cursors for unchanged streams. Never retain a stale project label
                // when a newly discovered directory creates a name collision.
                if let active=archive,!items.0.contains(where:{$0.thread==active.source.thread && $0.path==active.source.path}) {archive=nil}
                for source in items.0 where streams[source.thread] != nil {
                    if streams[source.thread]?.source.path != source.path {
                        streams[source.thread]=nil;lastFold[source.thread]=nil
                    } else {streams[source.thread]?.source=source}
                }
                let freshLinks=Set(items.0.compactMap(\.parentThread))
                for id in freshLinks.subtracting(linked) {streams.removeValue(forKey:id);lastFold[id]=nil}
                linked=freshLinks
                let allowed=Set(items.0.map(\.thread))
                streams=streams.filter{allowed.contains($0.key)}
                failed.formIntersection(allowed);loading.formIntersection(allowed)
            }
            entries=items.0;invalid=items.1;checked=now
        }
        var result=UsageScan()
        let count=entries.count
        let start=ProcessInfo.processInfo.systemUptime
        var wanted=Set(entries.prefix(12).map(\.thread))
        wanted.formUnion(loading)
        let quota=force ? count:24
        if count>0 {
            for n in 0..<min(count,quota) {wanted.insert(entries[(round+n)%count].thread)}
            round=(round+quota)%count
        }
        var probes=0
        for item in entries where wanted.contains(item.thread) || streams[item.thread]==nil {
            if cancellation(){throw UsageError.interrupted}
            if result.bytes>=budget || (probes>0 && ProcessInfo.processInfo.systemUptime-start>0.18) {break}
            if let active=archive,item.compressed,item.thread != active.source.thread {continue}
            probes+=1
            let id=item.thread
            if streams[id]==nil {
                var cached:UsageStream
                do {cached=try db.load(id)}
                catch is DecodingError {try db.transaction{try db.clear(id)};cached=UsageStream()}
                streams[id]=UsageSession(source:item,stream:cached);lastFold[id]=nil
                dirty=true
            }
            streams[id]?.source=item
            do {
                try autoreleasepool {
                    let size=try ingest(item,db:db,maximum:min(4*1024*1024,budget-result.bytes),cancellation:cancellation)
                    result.bytes+=size
                }
                // Fold once the last chunk has landed. An early pass on a small prefix
                // must never suppress reduction of the final chunk until the next restart.
                let inProgress=loading.contains(id)
                let large=(streams[id]?.stream.points.count ?? 0)>20_000 || (streams[id]?.stream.quotas.count ?? 0)>20_000
                if inProgress {lastFold[id]=nil}
                if inProgress ? large : (lastFold[id]==nil || now-(lastFold[id] ?? 0)>600) {
                    let keep=item.segmented || item.child || linked.contains(id) || streams[id]?.stream.cursor.inherited==true
                    streams[id]?.stream.reduceHistory(before:now-7200,keepBoundaries:keep)
                    if !inProgress {lastFold[id]=now}
                }
                failed.remove(id)
                if !item.compressed && result.watches.count<8 {result.watches.append(item.path)}
            } catch UsageError.invalidFile {failed.insert(id);loading.remove(id)}
            catch is CocoaError {failed.insert(id);loading.remove(id)}
        }
        result.pending = !loading.isEmpty || streams.count<count
        if !result.pending {
            if dirty || force || history.due(now) || incomplete && !history.pending {
                try history.prepare(streams,db:db,home:home,now:now,force:force,cancel:cancellation)
            }
            if history.pending {
                result.bytes+=try history.step(db,adapter:adapter,budget:max(0,budget-result.bytes),cancel:cancellation)
                result.pending=history.pending
            }
            if history.consumeChange(){dirty=true}
        }
        if dirty || incomplete != result.pending || lastBad != failed || force {
            var view=history.assemble(streams,now:now,checking:result.pending)
            view.unreadable=invalid+failed.count
            view.pending=result.pending
            view.projectNames=projectNames;view.sessionCount=count;view.loadedSessions=max(0,streams.count-loading.count)
            view.archives=entries.lazy.filter(\.compressed).count
            view.decoderUnavailable=view.archives>0 && !UsageArchive.supported
            view.meteredProjects=Set(view.tasks.values.lazy.filter{$0.own.total>0}.map(\.project)).count
            result.report=view
            dirty=false;incomplete=result.pending;lastBad=failed
        }
        return result
    }
    private func fingerprint(_ file:FileHandle,_ start:UInt64,_ length:Int)throws->String {
        try file.seek(toOffset:start)
        let data=try file.read(upToCount:length) ?? Data()
        guard data.count==length else{throw UsageError.invalidFile}
        return Data(SHA256.hash(data:data).prefix(16)).base64EncodedString()
    }
    private func ingest(_ source:UsageSource,db:UsageDB,maximum:Int,cancellation:()->Bool)throws->Int {
        let url=source.path,tid=source.thread
        guard url.resolvingSymlinksInPath().path==url.path else{throw UsageError.invalidFile}
        var st=stat()
        guard lstat(url.path,&st)==0,st.st_mode & S_IFMT == S_IFREG,st.st_nlink==1,st.st_size>=0 else{throw UsageError.invalidFile}
        let size=UInt64(st.st_size),inode=UInt64(st.st_ino)
        let modified=Double(st.st_mtimespec.tv_sec)+Double(st.st_mtimespec.tv_nsec)*1e-9
        guard var c=streams[tid]?.stream.cursor else{throw UsageError.invalidFile}
        let sourceID=source.identity
        let refreshFork=c.fork && c.forkEnds==nil
        if !refreshFork && c.size==size && c.modified==modified && c.inode==inode && c.sourceID==sourceID && !loading.contains(tid) {return 0}
        let fd=Darwin.open(url.path,O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd>=0 else{throw UsageError.invalidFile}
        let file=FileHandle(fileDescriptor:fd,closeOnDealloc:true)
        defer {try? file.close()}
        var actual=stat()
        guard fstat(fd,&actual)==0,actual.st_ino==st.st_ino,actual.st_dev==st.st_dev else{throw UsageError.invalidFile}
        if source.compressed {
            do {
                return try ingestArchive(source,db:db,file:file,size:size,inode:inode,modified:modified,maximum:maximum,cancellation:cancellation)
            } catch {
                archive=nil;loading.remove(tid)
                throw error
            }
        }
        var rebuild=refreshFork || c.sourceID != sourceID || c.inode != inode || c.offset>size || size<c.size ||
            (size==c.size && modified != c.modified && !loading.contains(tid))
        if !rebuild && c.offset>0 {
            let n=min(c.offset,512)
            let a=try fingerprint(file,c.offset-n,Int(n)),h=try fingerprint(file,0,Int(n))
            rebuild=a != c.anchor || h != c.head
        }
        if rebuild {c=UsageCursor()}
        let end=min(size,c.offset+UInt64(maximum))
        let initial=c.offset
        var batch=UsageBatch()
        var offset=c.offset, pending=Data()
        try file.seek(toOffset:c.offset)
        try db.transaction {
            if rebuild {try db.clear(tid)}
            while offset<end {
                if cancellation(){throw UsageError.interrupted}
                guard let bytes=try file.read(upToCount:Int(min(end-offset,256*1024))),!bytes.isEmpty else {throw UsageError.invalidFile}
                try parse(bytes,offset:offset,source:source,cursor:&c,output:&batch,pending:&pending){try db.new(tid,$0)}
                offset+=UInt64(bytes.count)
            }
            c.sourceID=sourceID;c.size=size;c.inode=inode;c.modified=modified
            if c.offset>0 {
                let n=min(c.offset,512)
                c.anchor=try fingerprint(file,c.offset-n,Int(n));c.head=try fingerprint(file,0,Int(n))
            }
            if cancellation(){throw UsageError.interrupted}
            try db.save(tid,cursor:c,batch:batch)
        }
        if end<size {loading.insert(tid)} else {loading.remove(tid)}
        if rebuild {streams[tid]?.stream=UsageStream();lastFold[tid]=nil}
        streams[tid]?.stream.cursor=c
        for (id,t) in batch.turns {streams[tid]?.stream.turns[id]=t}
        streams[tid]?.stream.points.append(contentsOf:batch.points)
        streams[tid]?.stream.quotas.append(contentsOf:batch.quotas)
        if rebuild || !batch.turns.isEmpty || !batch.points.isEmpty || !batch.quotas.isEmpty {dirty=true}
        return Int(end-initial)
    }
    private func parse(_ bytes:Data,offset:UInt64,source:UsageSource,cursor c:inout UsageCursor,
                       output batch:inout UsageBatch,pending:inout Data,first:(String)throws->Bool)throws {
        func consume(_ line:Data)throws {
            try adapter.accept(line,source:source,cursor:&c,output:&batch,firstObservation:first)
        }
        var p=0
        while p<bytes.count {
            let lineEnd=bytes[p...].firstIndex(of:10) ?? bytes.count
            let piece=bytes[p..<lineEnd]
            if !c.skipping {
                // Ignore multi-megabyte tool output. Keep only a bounded envelope for lifecycle events.
                if pending.isEmpty && piece.count>240 && !Self.relevant(piece.prefix(240)) {
                    c.skipping=true
                } else {
                    pending.append(piece.prefix(max(0,131073-pending.count)))
                    if pending.count>131072 {
                        try consume(Data(pending.prefix(1400)))
                        pending.removeAll(keepingCapacity:true);c.skipping=true
                    }
                }
            }
            if lineEnd<bytes.count {
                if !c.skipping && Self.relevant(pending.prefix(240)) {try consume(pending)}
                c.skipping=false;pending.removeAll(keepingCapacity:true)
                c.offset=offset+UInt64(lineEnd+1)
            } else if c.skipping {c.offset=offset+UInt64(bytes.count)}
            p=lineEnd+1
        }
    }

    private func ingestArchive(_ source:UsageSource,db:UsageDB,file:FileHandle,size:UInt64,inode:UInt64,
                               modified:Double,maximum:Int,cancellation:()->Bool)throws->Int {
        let tid=source.thread
        if archive?.source.thread != tid || archive?.size != size || archive?.inode != inode || archive?.modified != modified {
            archive=try UsageArchive(source,size:size,inode:inode,modified:modified)
        }
        guard let reader=archive else{throw UsageError.invalidFile}
        let n=try reader.read(file,maximum:maximum,cancellation:cancellation){ bytes in
            try parse(bytes,offset:reader.logical,source:source,cursor:&reader.cursor,output:&reader.batch,
                      pending:&reader.pending){reader.new($0)}
            reader.logical+=UInt64(bytes.count)
        }
        guard reader.done else{loading.insert(tid);return n}
        if !reader.pending.isEmpty && !reader.cursor.skipping {
            try adapter.accept(reader.pending,source:source,cursor:&reader.cursor,output:&reader.batch){reader.new($0)}
        }
        var st=stat()
        guard fstat(file.fileDescriptor,&st)==0,st.st_ino==inode,st.st_size==size,
              Double(st.st_mtimespec.tv_sec)+Double(st.st_mtimespec.tv_nsec)*1e-9==modified else{throw UsageError.invalidFile}
        var c=reader.cursor
        c.sourceID=source.identity;c.inode=inode;c.modified=modified;c.size=size;c.offset=size;c.skipping=false
        try db.transaction {
            if cancellation(){throw UsageError.interrupted}
            try db.clear(tid)
            try db.save(tid,cursor:c,batch:reader.batch)
            if cancellation(){throw UsageError.interrupted}
        }
        streams[tid]?.stream=UsageStream(turns:reader.batch.turns,points:reader.batch.points,
                                        quotas:reader.batch.quotas,cursor:c)
        archive=nil;lastFold[tid]=nil;loading.remove(tid);dirty=true
        return n
    }
    private static let markers=["event_msg","turn_context","session_meta","compacted"].map{Data(("\""+$0+"\"").utf8)}
    private static func relevant(_ part:Data)->Bool {markers.contains{part.range(of:$0) != nil}}
}

// Old, closed turns are kept as hour/model buckets in RAM. The SQLite rows are untouched.
// Linked threads retain their original request boundaries for cross-thread deduplication.
extension UsageStream {
    private struct Bucket:Hashable {
        let owner:String,hour:Double,model:String,effort:String,speed:String,quality:String
    }
    mutating func reduceHistory(before cutoff:Double,keepBoundaries:Bool) {
        if !keepBoundaries && points.count>160 {
            var merged=[UsagePoint](),indices=[Bucket:Int]()
            let calendar=Calendar.current
            var interval:DateInterval?
            for p in points {
                guard p.at<cutoff,!p.owner.isEmpty,let row=turns[p.owner],
                      row.end != nil || row.state=="incomplete" else{merged.append(p);continue}
                let moment=Date(timeIntervalSince1970:p.at)
                if interval==nil || moment<interval!.start || moment>=interval!.end {interval=calendar.dateInterval(of:.hour,for:moment)}
                let bucket=Bucket(owner:p.owner,hour:interval?.start.timeIntervalSince1970 ?? p.at,model:p.model,effort:p.effort,speed:p.speed,quality:p.quality)
                if let index=indices[bucket] {
                    let a=merged[index]
                    merged[index]=UsagePoint(at:max(a.at,p.at),owner:p.owner,count:a.count+p.count,model:p.model,effort:p.effort,speed:p.speed,
                                              quality:p.quality,fingerprint:a.fingerprint,observations:a.requests+p.requests)
                } else {indices[bucket]=merged.count;merged.append(p)}
            }
            if merged.count<points.count {points=merged.sorted{$0.at<$1.at}}
        }
        if quotas.count>160 {
            var reduced=[UsageQuota](),positions=[String:Int]()
            for q in quotas {
                if q.at>=cutoff {reduced.append(q);continue}
                let key=q.id
                if let pos=positions[key] {
                    let prev=reduced[pos]
                    if prev.used==q.used && prev.reset==q.reset && prev.plan==q.plan && prev.at/600>=floor(q.at/600) {
                        // Retain the first and last measured values of each plateau.
                        if pos>0,let before=positions[key+"|first"],pos != before {
                            reduced[pos]=q;continue
                        }
                    } else {positions[key+"|first"]=reduced.count}
                } else {positions[key+"|first"]=reduced.count}
                positions[key]=reduced.count;reduced.append(q)
            }
            if reduced.count<quotas.count {quotas=reduced.sorted{$0.at<$1.at}}
        }
    }
}
