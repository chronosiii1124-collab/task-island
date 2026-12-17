// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import ApplicationServices

struct ProgressItem {
    let key:String
    let title:String?
    let percent:Int?
    var turn=false
    var window:String? = nil
}

struct ProgressScan {
    var complete:Bool
    var items:[ProgressItem]
    var ready=Set<String>()
    var approval=Set<String>()
    var outcomes=[String:Phase]()
    var possibleTurns=Set<String>()
    var ambiguous=Set<String>()
    var chatNames=[String:String]()
}

struct ProcessRead {
    var pid:pid_t
    var launch:Double
    var scan:ProgressScan
}

struct ProgramObservation {
    let watch:Watch
    let online:Bool
    let authorized:Bool
    let reads:[ProcessRead]
    var state:String {
        if !online {return "未运行 · 启动后自动跟进"}
        if watch.scanNative != true {return "已加入 · 未开启进度读取"}
        if !authorized {return "需要辅助功能权限"}
        if watch.bundleID==MuseSignals.bundle {
            if reads.contains(where:{!$0.scan.approval.isEmpty}) {return "Muse · 等待确认"}
            if reads.contains(where:{!$0.scan.items.isEmpty}) {return "Muse · 已识别任务状态"}
            if reads.contains(where:{$0.scan.complete && !$0.scan.ready.isEmpty}) {return "Muse · 已连接，等待新任务"}
        }
        if reads.contains(where:{!$0.scan.approval.isEmpty}) {return "发现确认按钮 · 等待操作"}
        if reads.contains(where:{$0.scan.items.contains{$0.turn}}) {return "正在生成 · 已识别对话按钮"}
        if reads.contains(where:{!$0.scan.complete}) {return "读取不完整 · 请核对窗口或切回会话识别"}
        if reads.contains(where:{!$0.scan.ready.isEmpty}) {return "已识别发送按钮 · 等待生成"}
        let count=reads.reduce(0){$0+$1.scan.items.count}
        return count==0 ? "暂无可读进度 · 请试跑或校准按钮" : "识别到 \(count) 条进度"
    }
}

// 只核对已跟进软件的导航控件或对话链接，不读取输入内容。
struct TaskSelection {
    let program:String
    let links:[String]
    let label:String?
    static func composer(pid:pid_t,observations:[ProgramObservation])->TaskSelection? {
        let reads=observations.filter{$0.watch.bundleID==MuseSignals.bundle && $0.authorized}
            .flatMap(\.reads).filter{$0.pid==pid && $0.scan.complete}
        guard reads.count==1,let scan=reads.first?.scan,scan.chatNames.count==1,
              let (key,name)=scan.chatNames.first,scan.ready.contains(key),
              name.count>=2,name.count<24,name != "主聊天" else {return nil}
        return TaskSelection(program:"Muse",links:[],label:name)
    }
    func confirmsCodex(_ thread:UUID)->Bool {
        program=="Codex" && !links.isEmpty && links.allSatisfy{UUID(uuidString:$0)==thread}
    }
    var fingerprint:Int {
        var h=Hasher()
        h.combine(program);h.combine(links)
        h.combine(program==AIProgram.dsh.name ? label.map(ConversationNavigation.stripTime) : label)
        return h.finalize()
    }
    func matches(_ jobs:[Job])->[Job] {
        let candidates=jobs.filter{$0.program==program}
        let exact=candidates.filter { job in
            let key=job.conversationID
            guard let key else {return false}
            return links.contains{$0.lowercased().contains(key.uuidString.lowercased())}
        }
        if !exact.isEmpty {
            guard Set(exact.compactMap(\.conversationID)).count==1 else {return []}
            // 进入同一会话可确认旧结果。并行工作只凭会话链接无法分清哪一项在等确认。
            let live=exact.filter{!$0.phase.result}
            return exact.filter{$0.phase.result} + (live.count==1 ? live : [])
        }
        if links.contains(where:{$0.range(of:"[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}",options:.regularExpression) != nil}) {return []}
        guard let label,label.count>=2,label.count<=150,
              !["主聊天","AI 会话","Muse 对话","Muse 任务","发送","停止"].contains(label) else {return []}
        let matches=candidates.filter{ConversationNavigation.namesMatch($0,label)}
        return matches.count==1 ? matches : []
    }
    func match(_ jobs:[Job])->Job? {
        let found=matches(jobs)
        return found.count==1 ? found.first : nil
    }
    static func read(pid:pid_t,program:String)->TaskSelection? {
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.05)
        func attr(_ node:AXUIElement,_ key:String)->CFTypeRef? {
            var value:CFTypeRef?
            return AXUIElementCopyAttributeValue(node,key as CFString,&value) == .success ? value : nil
        }
        func element(_ node:AXUIElement,_ key:String)->AXUIElement? {
            guard let raw=attr(node,key),CFGetTypeID(raw)==AXUIElementGetTypeID() else {return nil}
            return (raw as! AXUIElement)
        }
        let deadline=ProcessInfo.processInfo.systemUptime+(program==AIProgram.dsh.name ? 0.24 : 0.12)
        // DSH moves focus back to the editor after a click. Use AXSelected on its sidebar,
        // never an arbitrary button in the conversation. Reject duplicate or partial lists.
        if program==AIProgram.dsh.name,let window=element(app,kAXFocusedWindowAttribute) {
            guard let outline=ConversationNavigation.dshOutline(window,deadline:deadline) else {return nil}
            var queue=[outline],index=0,visited=Set<AXUIElement>()
            var rows=[String](),selected=[String]()
            while index<queue.count {
                guard index<3000,ProcessInfo.processInfo.systemUptime<deadline else {return nil}
                let node=queue[index];index+=1
                guard visited.insert(node).inserted,let role=attr(node,kAXRoleAttribute) as? String else {continue}
                if role=="AXRow" {
                    guard let value=attr(node,kAXTitleAttribute) as? String,value.count<=150 else {continue}
                    rows.append(ConversationNavigation.stripTime(value))
                    if attr(node,kAXSelectedAttribute) as? Bool == true {selected.append(value)}
                    continue
                }
                if ["AXTextArea","AXTextField","AXStaticText","AXSecureTextField","AXButton","AXToolbar","AXMenu"].contains(role) {continue}
                if let children=attr(node,kAXChildrenAttribute) as? [AXUIElement] {
                    queue+=children
                }
            }
            guard selected.count==1,let name=selected.first else {return nil}
            let title=ConversationNavigation.stripTime(name)
            guard rows.filter({$0==title}).count==1 else {return nil}
            return TaskSelection(program:program,links:[],label:name)
        }
        var ids=[String](),label:String?
        func collect(_ node:AXUIElement,_ keys:[String]) {
            for key in keys where ProcessInfo.processInfo.systemUptime<deadline {
                let raw=attr(node,key)
                guard let value=(raw as? URL)?.absoluteString ?? raw as? String,
                      value.count>=36,value.count<=2048 else {continue}
                if program==AIProgram.antigravity.name {
                    if let id=ConversationNavigation.agID(value) {ids.append(id.uuidString)}
                    continue
                }
                // 只保留 UUID，不保留网址、路径或查询参数。
                let pattern="[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"
                if let range=value.range(of:pattern,options:.regularExpression),
                   let id=UUID(uuidString:String(value[range])) {ids.append(id.uuidString)}
            }
        }
        var cursor=element(app,kAXFocusedUIElementAttribute)
        // Electron 的输入框到 AXWebArea 常隔八层以上。仍受时间上限约束。
        for _ in 0..<20 {
            guard let node=cursor, ProcessInfo.processInfo.systemUptime<deadline,
                  let role=attr(node,kAXRoleAttribute) as? String else {break}
            if ["AXButton","AXLink","AXRow","AXCell","AXRadioButton","AXTab"].contains(role) {
                collect(node,[kAXIdentifierAttribute,"AXDOMIdentifier",kAXURLAttribute])
                if label==nil {
                    let name=(attr(node,kAXTitleAttribute) as? String) ?? (attr(node,kAXDescriptionAttribute) as? String)
                    label=name?.trimmingCharacters(in:.whitespacesAndNewlines)
                }
            }
            if role=="AXWebArea" {collect(node,[kAXURLAttribute,kAXDocumentAttribute]);break}
            if role==kAXWindowRole || !ids.isEmpty {break}
            cursor=element(node,kAXParentAttribute)
        }
        if ids.isEmpty,ProcessInfo.processInfo.systemUptime<deadline,let window=element(app,kAXFocusedWindowAttribute) {
            collect(window,[kAXDocumentAttribute])
        }
        guard !ids.isEmpty || label != nil else {return nil}
        return TaskSelection(program:program,links:Array(Set(ids)).sorted(),label:ids.isEmpty ? label : nil)
    }
}

// 仅读取所选程序的进度控件和按钮标签，不读取窗口标题、文本框或对话。
enum ProgressReader {
    static func read(_ pid:pid_t,watch:Watch?=nil) -> ProgressScan {
        let app=AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app,0.08)
        let muse=watch?.bundleID==MuseSignals.bundle
        let budget=muse ? 1800 : 650
        let deadline=ProcessInfo.processInfo.systemUptime+(muse ? 0.35 : 0.18)
        var complete=true
        func attr(_ node:AXUIElement,_ key:String)->CFTypeRef? {
            var value:CFTypeRef?
            let status=AXUIElementCopyAttributeValue(node,key as CFString,&value)
            if status == .cannotComplete || status == .apiDisabled || status == .invalidUIElement {complete=false}
            return status == .success ? value : nil
        }
        guard let windows=attr(app,kAXWindowsAttribute) as? [AXUIElement] else {
            return ProgressScan(complete:false,items:[])
        }
        var result=ProgressScan(complete:true,items:[])
        for window in windows {
            let win=String(CFHash(window))
            var snapshot=ControlSnapshot(window:win)
            var queue=[window],index=0
            var seen=Set<AXUIElement>(), ordinals=[String:Int]()
            while index<queue.count {
                if index>=budget || ProcessInfo.processInfo.systemUptime>deadline {complete=false;break}
                let node=queue[index]
                index+=1
                if !seen.insert(node).inserted {continue}
                let role=attr(node,kAXRoleAttribute) as? String
                let namedControl=role==kAXButtonRole || (muse && (role=="AXLink" || role=="AXMenuButton" || role=="AXPopUpButton"))
                if muse && (role=="AXGroup" || role=="AXRow") {
                    for key in [kAXDescriptionAttribute,kAXTitleAttribute] {
                        guard let label=attr(node,key) as? String,label.count<=240 else {continue}
                        if MuseSignals.isTyping(label) {snapshot.museTyping=true}
                        else if MuseSignals.tagged(label) != nil || MuseSignals.states[label.lowercased()]?.active==true {
                            snapshot.buttons.insert(label)
                        }
                    }
                }
                if namedControl && watch != nil {
                    let labels=[kAXTitleAttribute,kAXDescriptionAttribute,kAXHelpAttribute].compactMap{attr(node,$0) as? String}
                    if muse {snapshot.recordMuseButton(labels)}
                    else {snapshot.buttons.formUnion(labels.filter{$0.count<=60})}
                } else if role==kAXProgressIndicatorRole {
                    var percent:Int?
                    if let v=attr(node,kAXValueAttribute) as? NSNumber,
                       let hi=attr(node,kAXMaxValueAttribute) as? NSNumber,
                       let lo=attr(node,kAXMinValueAttribute) as? NSNumber, hi.doubleValue>lo.doubleValue {
                        let fraction=(v.doubleValue-lo.doubleValue)/(hi.doubleValue-lo.doubleValue)
                        if fraction.isFinite && (0...1).contains(fraction) {percent=Int(floor(100*fraction))}
                    }
                    let raw=(attr(node,kAXTitleAttribute) as? String) ?? (attr(node,kAXDescriptionAttribute) as? String) ?? ""
                    let clean=raw.replacingOccurrences(of:"[0-9]+([.,][0-9]+)?\\s*[%％]",with:"",options:.regularExpression)
                    let label=Job.brief(clean)
                    let ident=(attr(node,kAXIdentifierAttribute) as? String).flatMap { $0.isEmpty ? nil : $0 }
                    let key=ident ?? String(CFHash(node))
                    let n=ordinals[key,default:0]
                    ordinals[key]=n+1
                    snapshot.bars.append(ProgressItem(key:win+"/"+key+"#"+String(n),title:label,percent:percent))
                }
                if (!namedControl || muse && role=="AXLink") && role != kAXProgressIndicatorRole && role != kAXTextFieldRole && role != kAXTextAreaRole,
                   let children=attr(node,kAXChildrenAttribute) as? [AXUIElement] {
                    let room=max(0,budget-queue.count)
                    if children.count>room {complete=false}
                    queue.append(contentsOf:children.prefix(room))
                }
            }
            if let watch {snapshot.classify(watch,scan:&result)} else {result.items+=snapshot.bars}
        }
        result.complete=complete
        return result
    }
}

// 控件身份仅用于内存中的匹配，任务本身使用独立 UUID。
// 完整采样连续三次找不到进度条，才将任务转为待确认。
struct ProgramTracker {
    private struct Entry {
        var owner:String
        var job:Job
        var missed=0
        var readyCount=0
        var present=true
        // Muse 丢失可读控件时短暂保留关联，不显示任务，也不猜测审批或结果。
        var suspendedAt:Double?
        func canReconnect(to caption:String?)->Bool {
            guard suspendedAt != nil else {return true}
            guard let old=job.localName,let caption else {return job.localName==caption}
            return old==caption || MuseSignals.refinedTitle(old,caption)
        }
    }
    private var entries=[String:Entry]()
    private var current=[String:String]()
    private var lastReady=[String:Double]()
    private var serial=[String:Int]()
    private(set) var states=[String:String]()
    mutating func update(_ observations:[ProgramObservation], now:Double)->[Job] {
        let retained=Set(observations.filter{$0.watch.scanNative==true && $0.authorized}.map{$0.watch.id})
        entries=entries.filter { _,entry in
            guard retained.contains(entry.owner) else {return false}
            if let lost=entry.suspendedAt {return now-lost<30}
            return entry.job.phase.active || entry.job.updated>=now-86400
        }
        current=current.filter{entries[$0.value] != nil}
        lastReady=lastReady.filter{ now-$0.value<=12 && retained.contains(String($0.key.prefix(while:{$0 != "/"}))) }
        states=[:]
        for observation in observations {
            let owner=observation.watch.id
            states[owner]=observation.state
            guard retained.contains(owner) else {continue}
            let muse=observation.watch.bundleID==MuseSignals.bundle
            var seen=Set<String>(), ready=Set<String>(), approvals=Set<String>()
            var captions=[String:String]()
            for process in observation.reads {
                for signal in process.scan.approval {
                    approvals.insert("\(owner)/\(process.pid)/\(process.launch)/"+signal)
                }
                for signal in process.scan.ready {
                    ready.insert("\(owner)/\(process.pid)/\(process.launch)/"+signal)
                }
                // “停止”也可能是播放控件，只有同一进程、同一窗口的发送按钮确实消失后才认作生成。
                let prefix="\(owner)/\(process.pid)/\(process.launch)/"
                for (key,name) in process.scan.chatNames {captions[prefix+key]=name}
                // 只接受已经跟踪到的同窗口、同一任务的明确结果，跳过启动时出现的历史项。
                for (signal,phase) in process.scan.outcomes {
                    guard phase.result,let id=current[prefix+signal],var entry=entries[id],
                          entry.present,entry.job.phase.active else {continue}
                    entry.job.phase=phase;entry.job.updated=now;entry.suspendedAt=nil
                    entry.job.source="Muse 任务状态"
                    entry.present=false;entries[id]=entry;seen.insert(id)
                }
                var signals=process.scan.items
                for key in process.scan.ambiguous {lastReady.removeValue(forKey:prefix+key)}
                if process.scan.complete {
                    for key in process.scan.ready {lastReady[prefix+key]=now}
                    for key in process.scan.possibleTurns {
                        let live=current[prefix+key].flatMap{entries[$0]}.map{$0.present && $0.job.phase.active} ?? false
                        guard live || lastReady[prefix+key] != nil else {continue}
                        lastReady.removeValue(forKey:prefix+key)
                        states[owner]="已识别发送到停止的变化"
                        signals.append(ProgressItem(key:key,title:nil,percent:nil,turn:true))
                    }
                }
                for item in signals {
                    let key="\(owner)/\(process.pid)/\(process.launch)/"+item.key
                    var existing=current[key].flatMap{entries[$0]}
                    if let old=existing {
                        let reset=old.job.percent==100 && (item.percent ?? 100)<100
                        let resumed=old.job.phase == .done && item.percent != nil && item.percent != old.job.percent
                        if !old.present || reset || resumed || !old.canReconnect(to:captions[key]) {existing=nil}
                    }
                    if existing==nil {
                        serial[owner,default:0]+=1
                        let id=(item.turn ? "ax-turn-" : "ax-")+UUID().uuidString
                        let title=item.title ?? (item.turn ? "AI 对话 " : "进度任务 ")+String(serial[owner] ?? 1)
                        let job=Job(id:id,source:item.turn ? "界面识别" : "原生进度",title:title,phase:.running,percent:item.percent,start:now,updated:now,
                                    programName:observation.watch.name,nativePID:process.pid,nativeLaunch:process.launch,nativeWindow:item.window)
                        existing=Entry(owner:owner,job:job)
                        current[key]=id
                    }
                    guard var entry=existing else {continue}
                    seen.insert(entry.job.id)
                    if let name=captions[key] {entry.job.localName=name}
                    entry.missed=0;entry.readyCount=0;entry.suspendedAt=nil
                    if item.turn && entry.job.phase == .waiting && !approvals.contains(key) {
                        entry.job.phase = .running
                        entry.job.source="界面识别"
                    }
                    if entry.job.phase == .running {
                        entry.job.percent=item.percent
                        entry.job.updated=now
                        if let name=item.title {entry.job.title=name}
                        if !item.turn && item.percent==100 {
                            entry.job.phase = .waiting
                            entry.job.source="进度已满 · 请确认"
                        }
                    }
                    entries[entry.job.id]=entry
                }
            }
            // 审批按钮只更新已观察到的同窗口任务，不执行任何点击。
            for key in approvals {
                guard let id=current[key],var entry=entries[id],entry.present,entry.job.phase.active,
                      entry.canReconnect(to:captions[key]) else {continue}
                seen.insert(id)
                entry.readyCount=0;entry.missed=0;entry.suspendedAt=nil
                if entry.job.phase == .running {
                    entry.job.phase = .waiting;entry.job.updated=now;entry.job.source="等待确认"
                }
                entries[id]=entry
            }
            var readyIDs=Set<String>()
            for key in ready {
                guard let id=current[key],var entry=entries[id],entry.canReconnect(to:captions[key]) else {continue}
                readyIDs.insert(id)
                guard let name=captions[key] else {continue}
                if !entry.present {
                    // A short-lived automatic sidebar rename can arrive after the second ready frame.
                    guard observation.watch.bundleID==MuseSignals.bundle,entry.job.phase == .done,
                          now-entry.job.updated<=15,let previous=entry.job.localName,
                          MuseSignals.refinedTitle(previous,name) else {continue}
                }
                entry.job.localName=name
                entries[id]=entry
            }
            let complete=observation.reads.allSatisfy{$0.scan.complete}
            for id in Array(entries.keys) where !seen.contains(id) {
                guard var entry=entries[id],entry.owner==owner,entry.present else {continue}
                if !complete && observation.online {entry.missed=0;entry.readyCount=0;entries[id]=entry;continue}
                let museTurn=muse && entry.job.isConversation && entry.job.phase.active
                if muse && entry.job.isConversation && entry.job.phase.result && readyIDs.contains(id) {
                    // 手动确认不改动 Muse。两次空闲后释放原窗口供下一轮使用。
                    entry.readyCount+=1
                    if entry.readyCount>=2 {entry.present=false}
                    entries[id]=entry
                    continue
                }
                if readyIDs.contains(id) && (entry.job.phase == .running || museTurn) {
                    entry.readyCount+=1
                    entry.missed=0
                    if entry.readyCount>=2 {
                        entry.job.phase = .done
                        entry.job.updated=now
                        entry.suspendedAt=nil
                        entry.present=false
                    }
                    entries[id]=entry
                    continue
                }
                entry.readyCount=0
                entry.missed+=1
                if !observation.online || entry.missed>=3 {
                    if museTurn {
                        if observation.online {
                            if entry.suspendedAt==nil {entry.suspendedAt=now}
                            if observation.reads.allSatisfy({$0.scan.items.isEmpty && $0.scan.approval.isEmpty}) {
                                states[owner]="Muse · 进度暂不可读"
                            }
                            entries[id]=entry
                        } else {entries[id]=nil}
                        continue
                    }
                    entry.present=false
                    if entry.job.phase == .running {
                        entry.job.phase = .waiting
                        entry.job.updated=now
                        entry.job.source=observation.online ? "信号消失 · 请确认" : "软件已退出 · 请确认"
                    }
                }
                entries[id]=entry
            }
        }
        return entries.values.compactMap{$0.suspendedAt==nil ? $0.job : nil}
    }
    mutating func resolve(_ id:String,phase:Phase,now:Double) {
        guard phase.result,var entry=entries[id] else {return}
        entry.job.phase=phase
        entry.job.updated=now
        entry.job.source="已手动确认"
        entries[id]=entry
    }
}
