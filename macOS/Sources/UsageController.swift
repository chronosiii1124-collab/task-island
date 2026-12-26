// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit

enum UsagePage:String,CaseIterable {
    case overview="总览",tasks="任务",projects="项目",models="模型与代理",alerts="提醒",settings="采集设置"
    var icon:String {
        switch self {
        case .overview:return "chart.xyaxis.line"
        case .tasks:return "checklist"
        case .projects:return "folder"
        case .models:return "point.3.connected.trianglepath.dotted"
        case .alerts:return "bell"
        case .settings:return "slider.horizontal.3"
        }
    }
}
final class UsageController:ObservableObject {
    private let work=DispatchQueue(label:"local.taskpet.usage",qos:.utility)
    private let engine:UsageEngine
    private let worker:UsageWorker
    private var stopFlag=Progress(totalUnitCount:1)
    private var generation=0,active=false,busy=false
    private var nextRefresh=0.0, nextIndex=0.0, lastToast=0.0, started=0.0
    private var pendingForce=false
    private var timer:Timer?
    private var watchers=[URL:SessionChanges]()
    private var pendingToast=[UsageNotice]()
    private var policy=UsageAlertPolicy()
    private let defaults:UserDefaults
    private let settingsKey="islandUsage49.v1"
    private var receiptKey:String {"usageNotices."+settings.zone.rawValue}
    @Published var settings:UsageSettings {
        didSet {
            if let data=try? JSONEncoder().encode(settings) {defaults.set(data,forKey:settingsKey)}
            if oldValue.enabled != settings.enabled || oldValue.zone != settings.zone || oldValue.areas != settings.areas || oldValue.scope != settings.scope {
                reset()
            }
            changed?()
        }
    }
    @Published var data=UsageSnapshot() {
        didSet {cached.removeAll()}
    }
    private struct FilterKey:Hashable {let range:Range<Double>,project:String?}
    private var cached=[FilterKey:UsageAggregate]()
    func aggregate(project:String?=nil)->UsageAggregate {
        let key=FilterKey(range:range,project:project)
        if let value=cached[key] {return value}
        if cached.count>7 {cached.removeAll()}
        let value=UsageAggregate(data,range:key.range,project:project)
        cached[key]=value;return value
    }
    @Published var exact=[UsagePoint]()
    private func fetchDetail() {
        exact=[]
        guard let id=selected,let row=data.tasks[id],
              data.family(id).contains(where:{$0.points.contains(where:{$0.observations != nil})}) else{return}
        let gen=generation
        work.async{[weak self,engine] in
            let values=try? engine.detail(row)
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation==gen,self.selected==id else{return}
                if let values {self.exact=values}
            }
        }
    }
    @Published var selected:String? {didSet {fetchDetail()}}
    @Published var page=UsagePage.overview
    @Published var selectedProject:String?
    @Published var auditExpanded=false
    @Published var restoredOnly=false
    func showRecovered() {
        selected=nil;selectedProject=nil;period = .all;restoredOnly=true;page = .tasks
    }
    @Published var period=UsagePeriod.seven
    @Published var from=Calendar.current.date(byAdding:.day,value:-6,to:Date()) ?? Date()
    @Published var to=Date()
    @Published var error=""
    @Published var message=""
    @Published var toast:UsageNotice?
    @Published var notices=[UsageNotice]()
    @Published var refreshing=false
    @Published var titles=[String:String]()
    @Published var now=Date().timeIntervalSince1970
    @Published var lastCheck=0.0
    var changed:(()->Void)?
    var canShowNotice:(()->Bool)?
    var show:((String?)->Void)?
    var windowVisible=false
    var enabled:Bool {settings.enabled}
    var quota:UsageQuota? {enabled && error.isEmpty ? data.badge(settings,now:now):nil}
    var range:Range<Double> {period.interval(now:Date(timeIntervalSince1970:now),from:from,to:to)}
    var listTitle:String {
        guard error.isEmpty else{return "采集暂不可用"}
        if data.pending {return "正在补齐用量…"}
        if let q=data.windows(now:now).filter({$0.fresh(now)}).min(by:{$0.remaining<$1.remaining}) {
            return q.label+"剩余 "+UsageText.percent(q.remaining)
        }
        if !settings.automatic && settings.folders.isEmpty {return "选择用量项目"}
        return data.history.isEmpty ? "用量中心":"额度待更新"
    }
    init(defaults:UserDefaults,engine:UsageEngine=UsageEngine()) {
        self.defaults=defaults
        self.engine=engine;worker=UsageWorker(engine)
        var initial=UsageSettings()
        if let stored=defaults.data(forKey:settingsKey) {
            if let decoded=try? JSONDecoder().decode(UsageSettings.self,from:stored) {initial=decoded}
        } else if defaults === UserDefaults.standard {
            // Production defaults. Test suites remain opt-in and never touch user logs.
            initial.enabled=true;initial.scope = .automatic
        }
        settings=initial
    }
    deinit {timer?.invalidate()}
    func start() {
        guard !active else{return}
        active=true;reset()
    }
    func stop() {
        active=false;reset()
    }
    private func reset() {
        stopFlag.cancel();stopFlag=Progress(totalUnitCount:1)
        generation+=1;busy=false;pendingForce=false
        timer?.invalidate();timer=nil;watchers.removeAll()
        data=UsageSnapshot();titles=[:];notices=[];pendingToast=[];toast=nil
        selected=nil;selectedProject=nil;restoredOnly=false;auditExpanded=false
        error="";message="";refreshing=false;lastCheck=0
        now=Date().timeIntervalSince1970
        policy=UsageAlertPolicy(receipts:defaults.dictionary(forKey:receiptKey) as? [String:Double] ?? [:])
        work.async{[worker] in worker.stop()}
        guard active && enabled else{return}
        started=now;nextIndex=0;nextRefresh=0;lastToast=0
        let pulse=Timer(timeInterval:1,repeats:true){[weak self] _ in self?.tick()}
        pulse.tolerance=0.15;timer=pulse
        RunLoop.main.add(pulse,forMode:.common)
        refresh(force:true)
    }
    private func tick() {
        guard active && enabled else{return}
        let t=Date().timeIntervalSince1970
        if windowVisible || toast != nil || Int(t)%10==0 {now=t}
        if toast != nil && t-lastToast>=7 {toast=nil;changed?()}
        if toast==nil,t-lastToast>30,!pendingToast.isEmpty,canShowNotice?() ?? true {
            pendingToast.removeAll{t-$0.at>90}
            if !pendingToast.isEmpty {toast=pendingToast.removeFirst();lastToast=t;changed?()}
        }
        if t>=nextRefresh {refresh()}
    }
    func jobsChanged(_ jobs:[Job]) {
        guard enabled,active else{return}
        var names=[String:String]()
        var hasNew=false
        for job in jobs {
            guard let id=Self.identity(job) else{continue}
            if let row=data.tasks[id] {
                if let title=Job.safeConversationTitle(job.displayName),!["Orca 对话","Codex 对话"].contains(title),!row.title.hasPrefix("Orca ·") {names[id]=title}
                if job.phase.result && row.turn.end==nil {hasNew=true}
            } else if job.phase.active {hasNew=true}
        }
        if names != titles {titles=names}
        if hasNew,Date().timeIntervalSince1970>=nextIndex {refresh(checkIndex:true)}
    }
    static func identity(_ job:Job)->String? {
        guard let origin=job.origin,job.id.hasPrefix("orca-turn-") || job.id.hasPrefix("codex-turn-"),
              let turn=usageUUID(String(job.id.suffix(36))) else{return nil}
        return origin.uuidString.lowercased()+"/"+turn
    }
    func task(_ job:Job)->UsageTask? {
        guard enabled else{return nil}
        if let key=Self.identity(job) {return data.tasks[key]}
        guard job.id.hasPrefix("hub-"),let thread=job.origin?.uuidString.lowercased() else{return nil}
        let hits=data.tasks.values.filter{row in
            row.turn.thread==thread && row.turn.start.rounded(.down)<=job.start &&
                job.start<=(row.turn.end ?? row.last+120) && !row.child
        }
        return hits.count==1 ? hits.first:nil
    }
    func name(_ row:UsageTask)->String {titles[row.id] ?? row.title}
    func showAllProjects() {
        selected=nil;selectedProject=nil;period = .all;page = .projects
    }
    func dismissToast() {toast=nil;changed?()}
    func refresh(force:Bool=false,checkIndex:Bool=false) {
        guard active && enabled else{return}
        guard !busy else{pendingForce=pendingForce || force;return}
        busy=true
        if force {refreshing=true}
        let gen=generation,config=settings
        let t=Date().timeIntervalSince1970
        if force || checkIndex {nextIndex=t+3}
        nextRefresh=t+3
        let flag=stopFlag
        work.async{[weak self,worker] in
            let result=Result{try worker.read(config,now:t,force:force,index:checkIndex,cancel:{flag.isCancelled})}
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation==gen,self.active,self.enabled else{return}
                self.busy=false;self.refreshing=false;self.now=Date().timeIntervalSince1970
                switch result {
                case .success(let scan):
                    self.error="";self.lastCheck=self.now
                    self.updateWatches(scan.watches)
                    if let report=scan.report {
                        let old=self.selected.flatMap{self.data.tasks[$0]}
                        self.data=report
                        if let focus=self.selectedProject,!report.projectNames.contains(focus) {self.selectedProject=nil}
                        if let old,let new=report.tasks[old.id],old.points.count != new.points.count || old.own != new.own {self.fetchDetail()}
                        self.alert(report)
                        self.changed?()
                    }
                    if scan.pending {
                        DispatchQueue.main.asyncAfter(deadline:.now()+0.12){[weak self] in
                            guard let self,self.generation==gen else{return}
                            self.refresh()
                        }
                    }
                case .failure(let e):
                    self.error=(e as? UsageError) == .invalidScope ? "目录不可用或与隔离规则冲突，请检查采集设置。":"本机索引或统计库暂不可读，保留上次结果。"
                    self.nextRefresh=self.now+12
                    self.changed?()
                }
                if self.pendingForce {self.pendingForce=false;self.refresh(force:true)}
            }
        }
    }
    private func updateWatches(_ urls:[URL]) {
        let wanted=Set(urls)
        watchers=watchers.filter{wanted.contains($0.key) && $0.value.valid}
        for url in urls where watchers[url]==nil {
            watchers[url]=SessionChanges(log:url){[weak self] in
                guard let self,self.enabled,Date().timeIntervalSince1970>=self.nextRefresh-2.35 else{return}
                self.refresh()
            }
        }
    }
    private func alert(_ report:UsageSnapshot) {
        let front=NSWorkspace.shared.frontmostApplication?.bundleIdentifier.map{AIProgram.identify($0)?.name ?? "其他"}
        let list=policy.evaluate(report,settings:settings.alerts,now:now,front:front,since:max(started,now-90))
        guard !list.isEmpty else{return}
        defaults.set(policy.receipts,forKey:receiptKey)
        notices=Array((list+notices).prefix(60))
        pendingToast.append(contentsOf:list.prefix(2))
    }
    func add(_ url:URL,as alias:String?=nil) {
        let folder=url.standardizedFileURL
        guard folder.isFileURL,folder.resolvingSymlinksInPath().path==folder.path,
              (try? folder.resourceValues(forKeys:[.isDirectoryKey,.volumeIsLocalKey])).map({$0.isDirectory==true && $0.volumeIsLocal==true})==true,
              let original=Job.shortIdentity(alias ?? folder.lastPathComponent) else{message="请选择本地项目实体目录。";return}
        var next=settings
        next.folders.removeAll{$0.path==folder.path}
        // Same basename in another directory must not silently merge two projects.
        var label=original
        if alias==nil {
            let existing=Set(next.folders.map(\.project))
            var n=2
            while existing.contains(label) {
                label=String(original.prefix(54))+" (\(n))";n+=1
            }
        }
        next.folders.append(UsageFolder(path:folder.path,project:label))
        guard next.folders.count<=256,next.checked(home:engine.home).count==next.folders.count else{
            message="目录太宽、已在其他分区，或与当前业务不符。";return
        }
        settings=next
    }
    func erase() {
        let area=settings.zone
        var next=settings;next.enabled=false;settings=next
        defaults.removeObject(forKey:receiptKey)
        let gen=generation
        work.async{[weak self,engine] in
            let ok=(try? engine.erase(area)) != nil
            DispatchQueue.main.async { [weak self] in
                guard let self,self.generation==gen else{return}
                self.message=ok ? "已清空当前分区的用量缓存，重新开启后会从原日志补齐。":"缓存未能清空，请检查目录权限。"
            }
        }
    }
}
