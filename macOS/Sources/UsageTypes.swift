// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
// This file has no UI, network, notification or task-detection dependencies.
import Foundation
import CryptoKit

enum UsageError:Error {case database,index,invalidFile,invalidScope,interrupted}
func usageFingerprint(_ string:String)->String {
    SHA256.hash(data:Data(string.utf8)).prefix(16).map{String(format:"%02x",$0)}.joined()
}
func usageUUID(_ value:Any?)->String? {
    guard let s=value as? String,let id=UUID(uuidString:s) else {return nil}
    return id.uuidString.lowercased()
}
func usageLabel(_ raw:Any?)->String? {
    guard let s=raw as? String,s.utf8.count<=64,
          s.range(of:#"^[a-zA-Z0-9][a-zA-Z0-9._:+-]{0,63}$"#,options:.regularExpression) != nil,
          s.range(of:#"(?i)sk-|token|password|secret|cookie|key|[a-z0-9]{24,}"#,options:.regularExpression)==nil else {return nil}
    return s
}

enum UsageZone:String,CaseIterable,Codable {
    case personal,groupa,groupb
    var title:String {switch self {case .personal:return "通用";case .groupa:return "分区A";case .groupb:return "分区B"}}
    static let groupaWords=["分区A","甲组","A组项目","groupa"].map{$0.lowercased()}
    static let groupbWords=["分区B","乙组","groupb"].map{$0.lowercased()}
    // Only constant expressions are interpolated. Scope is enforced before any session row is fetched.
    var discoveryPredicate:String {
        func contains(_ words:[String])->String {
            "("+words.map{"instr(lower(t.cwd),'"+$0+"')>0"}.joined(separator:" OR ")+")"
        }
        let groupa=contains(Self.groupaWords),groupb=contains(Self.groupbWords)
        return (self == .groupa ? "":"NOT ")+groupa+" AND "+(self == .groupb ? "":"NOT ")+groupb
    }
    func accepts(_ path:String)->Bool {
        guard path.hasPrefix("/"),path != "/", !path.contains("\0"), !path.contains("/../"),
              !path.contains("/./"), !path.contains("//") else {return false}
        let name=path.lowercased()
        let groupa=Self.groupaWords.contains{ name.contains($0) }
        let groupb=Self.groupbWords.contains{ name.contains($0) }
        return (!groupa || self == .groupa) && (!groupb || self == .groupb)
    }
}
struct UsageFolder:Codable,Hashable,Identifiable {
    let path:String
    let project:String
    var id:String {usageFingerprint(path)}
    static func canonical(_ path:String,home:URL)->String {
        let workspace=home.appendingPathComponent("Projects").path
        let entrance=workspace+"/Orca/项目入口/"
        guard path.hasPrefix(entrance) else{return path}
        let suffix=String(path.dropFirst(entrance.count))
        guard !suffix.isEmpty,!suffix.contains("/") else{return path}
        return workspace+"/"+(suffix=="任务岛" ? "任务桌宠":suffix)
    }
    static func defaults(home:URL)->[UsageFolder] {
        ["Projects/任务桌宠","Projects/Orca/项目入口/任务岛"].map{
            UsageFolder(path:home.appendingPathComponent($0).path,project:"任务岛")
        }
    }
}
enum QuotaBadge:String,Codable,CaseIterable {
    case off="关闭", low="仅低余额", lowest="剩余最少", weekly="周额度", short="短时额度"
}
struct UsageAlerts:Codable,Equatable {
    var low=true, task=false, sustained=false, background=false, spike=false, forecast=false, completion=false
    var percent=15, taskWan=200, minutes=45, backgroundWan=20, multiplier=3
}
enum UsageScope:String,Codable,CaseIterable {
    case automatic="全部项目", manual="手动选择"
}
struct UsageSettings:Codable,Equatable {
    // Optional for build 49 preference migration. A missing mode selects discovery.
    var selectedScope:UsageScope?
    var scope:UsageScope {
        get { selectedScope ?? .automatic }
        set { selectedScope=newValue }
    }
    var automatic:Bool {scope == .automatic}
    var reserved:[String] {areas.filter{$0.key != zone.rawValue}.flatMap{$0.value.map(\.path)}.sorted()}

    var enabled=false
    var badge=QuotaBadge.low
    var zone=UsageZone.personal
    var areas=[String:[UsageFolder]]()
    var alerts=UsageAlerts()
    var folders:[UsageFolder] {
        get {areas[zone.rawValue] ?? []}
        set {areas[zone.rawValue]=newValue}
    }
    func checked(home:URL)->[UsageFolder] {
        let other=Set(reserved.map{$0.lowercased()})
        var used=Set<String>()
        return folders.filter { f in
            let url=URL(fileURLWithPath:f.path)
            return !other.contains(f.path.lowercased()) && zone.accepts(f.path) && zone.accepts("/"+f.project) &&
                f.path != home.path && f.path != home.appendingPathComponent("Projects").path &&
                f.path != home.appendingPathComponent("Projects/Orca/项目入口").path &&
                !f.project.isEmpty && f.project.count<=60 && !f.project.contains("/") &&
                url.standardizedFileURL.path==f.path && url.resolvingSymlinksInPath().path==f.path &&
                used.insert(f.path).inserted
        }
    }
}

// Cached input and reasoning are subsets. A missing breakdown remains unknown.
struct UsageCount:Codable,Equatable,Hashable {
    var input:Int=0, cached:Int?=0, output:Int=0, reasoning:Int?=0, total:Int=0
    var uncached:Int? {cached.map{input-$0}}
    init(input:Int=0,cached:Int?=0,output:Int=0,reasoning:Int?=0,total:Int=0) {
        self.input=input;self.cached=cached;self.output=output;self.reasoning=reasoning;self.total=total
    }
    init?(_ raw:Any?) {
        guard let obj=raw as? [String:Any] else{return nil}
        func number(_ k:String)->Int? {
            guard let x=obj[k] as? NSNumber, CFGetTypeID(x) != CFBooleanGetTypeID(),
                  x.doubleValue>=0,x.doubleValue<=1e13,x.doubleValue==Double(x.intValue) else{return nil}
            return x.intValue
        }
        guard let i=number("input_tokens"),let o=number("output_tokens"),let t=number("total_tokens"),t==i+o else{return nil}
        let c=number("cached_input_tokens"),r=number("reasoning_output_tokens")
        guard (c ?? 0)<=i,(r ?? 0)<=o else{return nil}
        self.init(input:i,cached:c,output:o,reasoning:r,total:t)
    }
    func minus(_ before:UsageCount)->UsageCount? {
        guard input>=before.input,output>=before.output,total>=before.total else{return nil}
        func part(_ a:Int?,_ b:Int?,limit:Int)->Int? {
            guard let a,let b,a>=b,a-b<=limit else{return nil}
            return a-b
        }
        return UsageCount(input:input-before.input,cached:part(cached,before.cached,limit:input-before.input),
                          output:output-before.output,reasoning:part(reasoning,before.reasoning,limit:output-before.output),total:total-before.total)
    }
    static func +(lhs:Self,rhs:Self)->Self {
        func add(_ a:Int?,_ b:Int?)->Int? {guard let a,let b else{return nil};return a+b}
        return Self(input:lhs.input+rhs.input,cached:add(lhs.cached,rhs.cached),output:lhs.output+rhs.output,
                    reasoning:add(lhs.reasoning,rhs.reasoning),total:lhs.total+rhs.total)
    }
}

struct UsageQuota:Codable,Hashable,Identifiable {
    let account:String, limit:String, plan:String
    let minutes:Int, used:Double, reset:Double?, at:Double
    var id:String {account+"|"+limit+"|"+String(minutes)}
    var cycle:String {id+"|"+String(reset ?? 0)}
    var remaining:Double {100-used}
    var label:String {
        switch minutes {
        case 10080:return "周额度"
        case 1440:return "24 小时"
        case let n where n%60==0:return "\(n/60) 小时"
        default:return "\(minutes) 分钟"
        }
    }
    func fresh(_ now:Double)->Bool {now>=at-5 && now-at<=1800 && (reset ?? .infinity)>now}
}

struct UsageTurn:Codable,Identifiable,Equatable {
    let thread:String,turn:String,root:String?,parent:String?
    let start:Double
    var end:Double?
    var state="running",model="",effort="",speed=""
    var id:String {thread+"/"+turn}
}
struct UsagePoint:Codable,Equatable {
    let at:Double, owner:String, count:UsageCount, model:String, effort:String, speed:String
    var quality:String
    let fingerprint:String
    var observations:Int?=nil // only in memory; exact per-request entries stay on disk
    var requests:Int {observations ?? 1}
}
struct UsageCursor:Codable {
    var offset:UInt64=0, inode:UInt64=0, size:UInt64=0, modified:Double=0
    var anchor="",head="",sourceID=""
    var previous:UsageCount?
    var inheritedBaseline:UsageCount?
    var initialCarry:UsageCount?
    var lastSample:Double?
    var lastBoundary:Double?
    var active=[String:UsageTurn]()
    var segment=0, anomalies=0, discarded=0, compactions=0
    var fork=false, inherited=false, skipping=false
    var forkEnds:Int?
}
struct UsageSource:Equatable {
    let thread:String, folder:String, project:String, provider:String, account:String
    let path:URL
    let child:Bool
    let parentThread:String?
    var folderPath="" // Only the exact selected working directory can contribute history.
    var indexedTotal:Int?
    var segmented:Bool {path.lastPathComponent.lowercased().contains(thread+"_")}
    var compressed:Bool {path.pathExtension.lowercased()=="zst"}
    var title:String="" // in process only; never serialized
    var identity:String {usageFingerprint([path.path,folder,account,parentThread ?? "",child ? "1":"0"].joined(separator:"\n"))}
}
struct UsageStream {
    var turns=[String:UsageTurn]()
    var points=[UsagePoint]()
    var quotas=[UsageQuota]()
    var cursor=UsageCursor()
}
struct UsageSession {
    var source:UsageSource
    var stream:UsageStream
}
struct UsageTask:Identifiable {
    var turn:UsageTurn
    let account:String, project:String, provider:String
    var title:String
    var id:String {turn.id}
    var child=false
    var link:String?
    var points=[UsagePoint]()
    var own=UsageCount()
    var children=[String]()
    var family=UsageCount()
    var last:Double {turn.end ?? points.last?.at ?? turn.start}
    var partial=false
    var recovery:UsageRecoveryKind?
    func live(_ now:Double)->Bool {turn.end==nil && turn.state=="running" && now-last<86400}
}
struct UsageSnapshot {
    var tasks=[String:UsageTask]()
    var roots=[String]()
    var history=[UsageQuota]()
    var unassigned=[UsagePoint]()
    var errors=0, excluded=0, pending=false, compactions=0, unreadable=0
    var updated=0.0
    var reduced=false
    var projectNames=[String]() // Index-derived labels, memory only, including sessions without a usage event.
    var projectCount:Int {projectNames.count}
    var sessionCount=0, loadedSessions=0
    var meteredProjects=0, archives=0, decoderUnavailable=false
    var audit=UsageAudit()
    var missingAgents:Int {tasks.values.filter{$0.child && $0.link==nil}.count}
    func family(_ id:String)->[UsageTask] {
        guard let row=tasks[id] else{return []}
        return [row]+row.children.compactMap{tasks[$0]}
    }
    func windows(now:Double)->[UsageQuota] {
        guard let newest=history.last else{return []}
        // Only the most recently observed account. Never merge different accounts or reset cycles.
        var ids=Set<String>()
        return history.reversed().prefix(while:{$0.at==newest.at}).filter{q in
            q.account==newest.account && q.plan==newest.plan && ids.insert(q.id).inserted
        }.sorted{a,b in a.minutes==b.minutes ? a.limit<b.limit : a.minutes<b.minutes}
    }
    func badge(_ settings:UsageSettings,now:Double)->UsageQuota? {
        guard settings.enabled && settings.badge != .off else{return nil}
        return windows(now:now).filter{ q in
            guard q.fresh(now) else{return false}
            switch settings.badge {
            case .off:return false
            case .low:return q.remaining<=Double(settings.alerts.percent)
            case .weekly:return q.minutes==10080
            case .short:return q.minutes<1440
            case .lowest:return true
            }
        }.min{$0.remaining<$1.remaining}
    }
}
