// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import Darwin

enum Locations {
    static let root = Bundle.main.bundleURL.deletingLastPathComponent()
    static var workspace: URL {
        if let path = UserDefaults.standard.string(forKey: "workspaceFolder"), path.hasPrefix("/") {
            return URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }
}

enum SourceError: Error { case unavailable }

struct CodexHealth:Equatable {
    var indexFailed=false
    var maxBytes:UInt64=0
    var large=0, retained=0
    var scanned=0, rejected=0, unreadable=0, missingStart=0, invalid=0
    var capped=false
    var issue:Bool {indexFailed || capped || rejected+unreadable+missingStart+invalid>0}
    var emptyText:String {issue ? "检测异常 · 重试中" : "暂无任务"}
    var report:String {
        if indexFailed {return "会话索引读取失败 · 待确认 \(retained)"}
        return "最大日志 \(maxBytes/1048576) MiB · 超过 64 MiB \(large) · 待确认 \(retained) · 已查 \(scanned) · 编号异常 \(rejected) · 日志读取失败 \(unreadable) · 缺开始信号 \(missingStart) · 索引行异常 \(invalid) · 超扫描上限 \(capped ? "是":"否")"
    }
}
struct Sample {
    var health:CodexHealth?
    var jobs = [Job]()
    // 只在内存里用于监听文件变动，不传给界面和通知。
    var idleCodexLogs = [URL]()
    var observations = [ProgramObservation]()
    var aiStates = [String:String]()
}

enum Recognition {
    static func primaryActive(_ program: String, rows: [Job], now: Double) -> Bool {
        rows.contains { job in
            job.turnApp != nil && job.program == program && (job.phase.active || now - job.updated < 5)
        }
    }
}

struct Scanner {
    var turns = LocalTurns()

    // 兼容旧调用方的两个参数不会启用额外来源。
    func scan(_ list: [Watch], scripts _: Bool = false, access: Bool, now: Double,
              running: [pid_t:Double], bundles: [pid_t:String] = [:], legacyAccess _: Bool? = nil) -> Sample {
        var result = Sample()
        // 先限制来源，再读取会话及界面。不能让旧配置通过目录或 PID 扩大读取范围。
        let programs = list.filter {
            $0.enabled && $0.kind == .program && AIProgram.identify($0.bundleID) != nil
        }
        turns.collect(programs, now: now, into: &result)

        for var watch in programs {
            guard let app = AIProgram.identify(watch.bundleID),
                  watch.usesControls || watch.supplementsControls,
                  !Recognition.primaryActive(app.name, rows: result.jobs, now: now) else { continue }
            if watch.supplementsControls { watch.scanNative = true }
            let pids = bundles.compactMap { pid, id in
                AIProgram.identify(id) == app ? pid : nil
            }.sorted()
            var reads = [ProcessRead]()
            if access && watch.scanNative == true {
                for pid in pids {
                    reads.append(ProcessRead(pid: pid, launch: running[pid] ?? 0,
                                             scan: ProgressReader.read(pid, watch: watch)))
                }
            }
            let observation = ProgramObservation(watch: watch, online: !pids.isEmpty,
                                                 authorized: access, reads: reads)
            if watch.supplementsControls {
                let primary = result.aiStates[watch.id] ?? "等待工作区信号"
                result.aiStates[watch.id] = access && !reads.isEmpty ? "界面补检 · " + observation.state :
                    primary + " · " + (access ? "软件未运行" : "补检需辅助功能")
            }
            result.observations.append(observation)
        }

        for watch in list where watch.enabled && (watch.kind == .manual || watch.kind == .demo) {
            let demo = watch.kind == .demo
            var phase = watch.phase, percent = watch.percent, updated = watch.end ?? now
            if demo {
                percent = min(100, max(0, Int((now - watch.start) * 100 / 30)))
                if now >= watch.start + 30 { phase = .done; updated = watch.start + 30 }
            }
            guard phase.active || updated >= now - 86400 else { continue }
            let program = watch.app.flatMap { name in
                AIProgram.allCases.first { $0.name == ProgramName.normalize(name) }?.name
            }
            result.jobs.append(Job(id: watch.id, source: demo ? "体验" : "手动", title: watch.name,
                                   phase: phase, percent: percent, start: watch.start, updated: updated,
                                   programName: demo ? nil : program))
        }
        return result
    }
}

// Accelerate DSH when an atomic cache update changes the directory. An event only
// requests a fresh sample. It never creates or completes an inferred task.
final class SessionChanges {
    private let source:DispatchSourceFileSystemObject
    private var queued=false
    private(set) var valid=true
    convenience init?(folder:URL,refresh:@escaping ()->Void) {
        self.init(url:folder,directory:true,delay:0.18,refresh:refresh)
    }
    convenience init?(log:URL,refresh:@escaping ()->Void) {
        self.init(url:log,directory:false,delay:0.06,refresh:refresh)
    }
    private init?(url:URL,directory:Bool,delay:Double,refresh:@escaping ()->Void) {
        guard url.resolvingSymlinksInPath().path==url.standardizedFileURL.path else {return nil}
        let fd=Darwin.open(url.path,O_EVTONLY | (directory ? O_DIRECTORY : 0) | O_CLOEXEC | O_NOFOLLOW)
        guard fd>=0 else {return nil}
        source=DispatchSource.makeFileSystemObjectSource(fileDescriptor:fd,eventMask:[.write,.delete,.rename,.revoke],queue:.main)
        source.setCancelHandler {Darwin.close(fd)}
        source.setEventHandler { [weak self] in
            guard let self else {return}
            if !source.data.intersection([.delete,.rename,.revoke]).isEmpty {
                valid=false;source.cancel();return
            }
            guard !queued else {return}
            queued=true
            DispatchQueue.main.asyncAfter(deadline:.now()+delay) { [weak self] in
                guard let self,self.valid else {return}
                self.queued=false
                refresh()
            }
        }
        source.resume()
    }
    deinit {source.cancel()}
}
