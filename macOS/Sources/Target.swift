import AppKit
import ApplicationServices
import SwiftUI

enum JumpResult {
    case located, requested, windowOnly, unavailable, details, failed
}

enum JobTarget {
    case codex(UUID)
    case orca(UUID,UUID?)
    case deepSeek(Job)
    case application(NSRunningApplication)
    case conversation(NSRunningApplication,Job)
    case page(URL)
    case details

    static func codexLink(_ id:UUID) -> URL {
        URL(string:"codex://threads/"+id.uuidString.lowercased())!
    }
    static func website(_ raw:String)->URL? {
        let value=raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard value.count<=2048,let parsed=URLComponents(string:value),
              parsed.scheme?.lowercased()=="https",let host=parsed.host,!host.isEmpty,
              parsed.user==nil,parsed.password==nil else {return nil}
        return parsed.url
    }
    static func origin(_ job:Job,workspace:URL=Locations.workspace)->UUID? {
        guard job.id.hasPrefix("hub-"),job.source=="Codex",
              !job.title.contains("/"),!["",".",".."].contains(job.title) else {return nil}
        let run=String(job.id.dropFirst(4))
        guard run.range(of:"^[0-9]{8}_[0-9]{6}_codex_[a-f0-9]{4}$",options:.regularExpression) != nil else {return nil}
        let project=workspace.appendingPathComponent(job.title)
        let link=project.appendingPathComponent("runs/.task-island").appendingPathComponent(run)
        guard link.resolvingSymlinksInPath().path == link.standardizedFileURL.path,
              let props=try? link.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              props.isRegularFile==true,props.fileSize==36,
              let text=try? String(contentsOf:link,encoding:.ascii) else {return nil}
        return UUID(uuidString:text)
    }
    var label:String {
        switch self {
        case .orca:return "打开对应的 Orca 对话"
        case .codex:return "打开对应的 Codex 会话"
        case .deepSeek(let job):return "定位对话 · "+job.displayName
        case .conversation(_,let job):return "定位对话 · "+job.displayName
        case .application(let a):return "前往"+(a.localizedName ?? "原应用")
        case .page(let url):return "前往 "+(url.host ?? "已关联网页")
        case .details:return "打开该任务详情"
        }
    }
    @MainActor func open() async -> JumpResult {
        let ns=NSWorkspace.shared
        switch self{
        case .deepSeek(let job):
            guard let app=await DeepSeekNavigation.openWindow(),!Task.isCancelled else {return .unavailable}
            guard job.turnApp == .dsh,AXIsProcessTrusted() else {return .windowOnly}
            return await ConversationNavigation.reveal(job,in:app,alreadyVisible:true)
        case .orca(let thread,let session):
            return await OrcaNavigation.open(thread:thread,expected:session)
        case .codex(let id):
            let url=Self.codexLink(id)
            guard let app=ns.urlForApplication(toOpen:url),Bundle(url:app)?.bundleIdentifier=="com.openai.codex" else { return .failed }
            guard ns.open(url) else {return .failed}
            guard AXIsProcessTrusted() else {return .requested}
            for delay:UInt64 in [120,240,450,650] {
                try? await Task.sleep(nanoseconds:delay*1_000_000)
                guard !Task.isCancelled else {return .requested}
                guard let front=ns.frontmostApplication,front.bundleIdentifier=="com.openai.codex" else {continue}
                let pid=front.processIdentifier
                let selection=await Task.detached {TaskSelection.read(pid:pid,program:"Codex")}.value
                if !Task.isCancelled,front.isActive,selection?.confirmsCodex(id)==true {return .located}
            }
            return .requested
        case .application(let app):
            return ConversationNavigation.activate(app) ? .located : .failed
        case .conversation(let app,let job):
            return await ConversationNavigation.reveal(job,in:app)
        case .page(let url):return ns.open(url) ? .located : .failed
        case .details:return .details
        }
    }
}

// 激活进程后窗口仍可能留在程序坞。先发送 DSH 的固定唤窗链接，再独立验证会话。
enum DeepSeekNavigation {
    static let bundle=AIProgram.dsh.rawValue
    static let link=URL(string:"dsh://open")!
    static func accepts(_ job:Job)->Bool {
        job.turnApp == .dsh || (job.program == AIProgram.dsh.name &&
            (job.id.hasPrefix("hub-") || job.source=="Skill" || job.nativePID != nil))
    }
    static func usable(_ window:[String:Any],pid:pid_t)->Bool {
        guard window["kCGWindowOwnerPID"] as? Int32 == pid,
              window["kCGWindowLayer"] as? Int == 0,
              (window["kCGWindowAlpha"] as? Double ?? 1)>0,
              let bounds=window["kCGWindowBounds"] as? NSDictionary,
              let rect=CGRect(dictionaryRepresentation:bounds) else {return false}
        return rect.width>=120 && rect.height>=80
    }
    static func visible(_ app:NSRunningApplication)->Bool {
        guard !app.isTerminated,!app.isHidden else {return false}
        // 只看本进程窗口的位置和尺寸，不需要获取屏幕内容。
        let entries=CGWindowListCopyWindowInfo([.optionOnScreenOnly,.excludeDesktopElements],kCGNullWindowID) as? [[String:Any]]
        return entries?.contains(where:{usable($0,pid:app.processIdentifier)}) == true
    }
    @MainActor static func openWindow() async ->NSRunningApplication? {
        let ws=NSWorkspace.shared
        let running=NSRunningApplication.runningApplications(withBundleIdentifier:bundle).first{!$0.isTerminated}
        guard !Task.isCancelled,let url=running?.bundleURL ?? ws.urlForApplication(withBundleIdentifier:bundle),
              url.isFileURL,let installed=Bundle(url:url),installed.bundleIdentifier==bundle else {return nil}
        if let running,running.isActive,visible(running) {return running}
        let types=installed.object(forInfoDictionaryKey:"CFBundleURLTypes") as? [[String:Any]] ?? []
        let handlesOpen=types.contains{($0["CFBundleURLSchemes"] as? [String])?.contains("dsh")==true}
        if let running,running.isHidden {running.unhide()}
        let config=NSWorkspace.OpenConfiguration()
        config.activates=true
        config.createsNewApplicationInstance=false
        config.promptsUserIfNeeded=false
        var launched:NSRunningApplication?
        // 明确指定已验证的应用，不经系统默认的 URL 处理器，也不向链接拼入会话或凭证。
        if handlesOpen {
            launched=try? await ws.open([link],withApplicationAt:url,configuration:config)
        }
        if launched==nil && !Task.isCancelled {
            launched=try? await ws.openApplication(at:url,configuration:config)
        }
        guard !Task.isCancelled,let app=launched ?? running,app.bundleIdentifier==bundle else {return nil}
        var active=false
        for delay:UInt64 in [0,80,160,240,400,600,800,1000,1200] {
            if delay>0 {try? await Task.sleep(nanoseconds:delay*1_000_000)}
            guard !Task.isCancelled,!app.isTerminated else {return nil}
            if app.isActive {
                if visible(app) {return app}
                if !active && AXIsProcessTrusted() {ConversationNavigation.raiseSingleWindow(app)}
                active=true
            } else if active {return nil}
        }
        return nil
    }
}

// 只在用户点具体任务后查找已选 AI 的会话入口。无需读取文本框、聊天正文或执行任意按钮。
enum ConversationNavigation {
    private static func attr(_ node:AXUIElement,_ key:String)->CFTypeRef? {
        var value:CFTypeRef?
        return AXUIElementCopyAttributeValue(node,key as CFString,&value) == .success ? value : nil
    }
    static func preferredWindow(_ ids:[String],original:String?)->Int? {
        if let original {
            let exact=ids.indices.filter{ids[$0]==original}
            if exact.count==1 {return exact[0]}
        }
        return ids.count==1 ? 0 : nil
    }
    private static func appWindows(_ app:NSRunningApplication)->[AXUIElement] {
        guard AXIsProcessTrusted(),!app.isTerminated else {return []}
        let root=AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root,0.06)
        return attr(root,kAXWindowsAttribute) as? [AXUIElement] ?? []
    }
    private static func raise(_ window:AXUIElement) {
        if attr(window,kAXMinimizedAttribute) as? Bool == true {
            AXUIElementSetAttributeValue(window,kAXMinimizedAttribute as CFString,kCFBooleanFalse)
        }
        AXUIElementPerformAction(window,kAXRaiseAction as CFString)
    }
    static func raiseSingleWindow(_ app:NSRunningApplication) {
        let windows=appWindows(app)
        if windows.count==1 {raise(windows[0])}
    }
    // 恢复窗口不依赖标题。Muse 的主窗口有时是 AXDialog，也可以被最小化。
    static func restore(_ job:Job,in app:NSRunningApplication)->Bool {
        guard activate(app) else {return false}
        let windows=appWindows(app)
        if let i=preferredWindow(windows.map{String(CFHash($0))},original:job.nativeWindow) {
            raise(windows[i])
        }
        return true
    }
    static func activate(_ app:NSRunningApplication)->Bool {
        guard !app.isTerminated else {return false}
        if app.isHidden {app.unhide()}
        NSApp.yieldActivation(to:app)
        if app.activate(options:[]) || app.isActive {return true}
        guard let url=app.bundleURL else {return false}
        let config=NSWorkspace.OpenConfiguration()
        config.activates=true
        NSWorkspace.shared.openApplication(at:url,configuration:config)
        return true
    }
    static let idPattern="[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}"
    static func namesMatch(_ job:Job,_ label:String)->Bool {
        let raw=label.trimmingCharacters(in:.whitespacesAndNewlines)
        guard (2...150).contains(raw.count) else {return false}
        func exact(_ value:String)->Bool {
            if let hash=job.navigationHash {return hash==Job.titleHash(value)}
            return value.count<24 && job.displayName==value
        }
        if exact(raw) {return true}
        guard job.program==AIProgram.dsh.name else {return false}
        let name=stripTime(raw)
        return name != raw && exact(name)
    }
    // DSH exposes a single AXRow title including time, e.g. “生成报告 18分钟”.
    static func stripTime(_ label:String)->String {
        label.replacingOccurrences(of:#"\s+(?:刚刚|昨天|前天|[0-9]{1,3}(?:秒|分钟|小时|天|周|个月)(?:前)?|[0-9]{1,3}[smhdw]|[01]?\d:[0-5]\d|2[0-3]:[0-5]\d)$"#,
                                   with:"",options:.regularExpression)
    }
    static func rank(_ job:Job,role:String,sidebar:Bool,links:[String],labels:[String])->Int {
        guard ["AXLink","AXButton","AXRow","AXCell","AXRadioButton","AXTab","AXGroup"].contains(role) else {return 0}
        if let id=job.conversationID,links.contains(where:{$0.lowercased().contains(id.uuidString.lowercased())}),
           role=="AXLink" || sidebar {return 2}
        guard sidebar,!links.contains(where:{$0.range(of:idPattern,options:.regularExpression) != nil}) else {return 0}
        let name=job.displayName
        guard !["AI 会话","Muse 对话","Muse 任务","取消","删除","批准","继续","确认","发送","停止","新旁聊","新建对话","新对话","主聊天"].contains(name),
              !name.hasPrefix("#"),!name.hasPrefix("对话 · ") else {
            return job.program=="Muse" && name=="主聊天" && labels.contains(name) ? 1 : 0
        }
        return labels.contains(where:{namesMatch(job,$0)}) ? 1 : 0
    }
    // DSH exposes its navigation as AXOutline. The conversation itself can contain
    // thousands of elements. Confirm a unique shallow outline before visiting rows.
    static func dshOutline(_ window:AXUIElement,deadline:Double)->AXUIElement? {
        var layer=[window],seen=Set<AXUIElement>()
        func attr(_ node:AXUIElement,_ key:String)->CFTypeRef? {
            var value:CFTypeRef?
            return AXUIElementCopyAttributeValue(node,key as CFString,&value) == .success ? value : nil
        }
        for _ in 0..<24 {
            var next=[AXUIElement](),matches=[AXUIElement]()
            for node in layer {
                guard seen.count<480,ProcessInfo.processInfo.systemUptime<deadline else {return nil}
                guard seen.insert(node).inserted,let role=attr(node,kAXRoleAttribute) as? String else {continue}
                if role=="AXOutline" {matches.append(node);continue}
                guard ["AXWindow","AXWebArea","AXGroup","AXScrollArea","AXSplitGroup","AXList","AXTabGroup"].contains(role) else {continue}
                if let kids=attr(node,kAXChildrenAttribute) as? [AXUIElement] {next+=kids.prefix(481)}
            }
            if !matches.isEmpty {return matches.count==1 ? matches.first : nil}
            if next.isEmpty {return nil}
            layer=next
        }
        return nil
    }
    static func destination(_ job:Job,in app:NSRunningApplication)->(AXUIElement,AXUIElement)? {
        guard AXIsProcessTrusted(),
              AIProgram.identify(app.bundleIdentifier) != nil || app.bundleIdentifier==MuseSignals.bundle else {return nil}
        var windows=appWindows(app)
        if let original=job.nativeWindow,app.bundleIdentifier==MuseSignals.bundle {
            windows=windows.filter{String(CFHash($0))==original}
            guard windows.count==1 else {return nil}
        }
        var queue=windows.map{($0,$0,false)}
        var seen=Set<AXUIElement>(),index=0
        var matches=[(AXUIElement,AXUIElement,Int)]()
        let deadline=ProcessInfo.processInfo.systemUptime+0.7
        if app.bundleIdentifier==AIProgram.dsh.rawValue {
            queue=[]
            for window in windows {
                guard let outline=dshOutline(window,deadline:deadline) else {return nil}
                queue.append((outline,window,true))
            }
        }
        while index<queue.count {
            guard index<3000,ProcessInfo.processInfo.systemUptime<deadline else {return nil}
            let (node,window,inside)=queue[index];index+=1
            if !seen.insert(node).inserted {continue}
            let role=attr(node,kAXRoleAttribute) as? String ?? ""
            if ["AXTextField","AXTextArea","AXStaticText","AXSecureTextField","AXMenu","AXToolbar"].contains(role) {continue}
            var sidebar=inside || role=="AXOutline"
            if ["AXGroup","AXList","AXScrollArea","AXSplitGroup","AXTable","AXWebArea"].contains(role) {
                let hints=[kAXDescriptionAttribute,kAXIdentifierAttribute,kAXSubroleAttribute,kAXTitleAttribute].compactMap{attr(node,$0) as? String}.filter{$0.count<65}.map{$0.lowercased()}
                if hints.contains(where:{["聊天消息","messages","chat messages","message list","composer"].contains($0)}) {continue}
                let parts=["sidebar","conversation-list","session-list","thread-list","axlandmarknavigation","chat-list","侧边栏","旁聊","会话列表","对话列表","历史对话","chats","conversations","sessions"]
                if hints.contains(where:{hint in parts.contains{hint==$0 || hint.hasPrefix($0+"-") || hint.hasSuffix("-"+$0)}}) {sidebar=true}
            }
            let candidate=app.bundleIdentifier==AIProgram.dsh.rawValue ? role=="AXRow" :
                ["AXLink","AXButton","AXRow","AXCell","AXRadioButton","AXTab"].contains(role)
            if candidate && (sidebar || role=="AXLink") {
                let links=[kAXIdentifierAttribute,"AXDOMIdentifier",kAXURLAttribute].compactMap{ key->String? in
                    let raw=attr(node,key)
                    return (raw as? URL)?.absoluteString ?? raw as? String
                }
                let names=[kAXTitleAttribute,kAXDescriptionAttribute].compactMap{attr(node,$0) as? String}
                let score=rank(job,role:role,sidebar:sidebar,links:links,labels:names)
                if score>0 {matches.append((node,window,score))}
            }
            if app.bundleIdentifier==AIProgram.dsh.rawValue && role=="AXRow" {continue}
            if let children=attr(node,kAXChildrenAttribute) as? [AXUIElement] {
                queue+=children.map{($0,window,sidebar)}
            }
        }
        guard let best=matches.map({$0.2}).max() else {return nil}
        let targets=matches.filter{$0.2==best}
        guard targets.count==1,let (node,window,_)=targets.first else {return nil}
        return (node,window)
    }
    // Only accept the desktop client's local conversation route. Query parameters
    // carry project identifiers and must never be mistaken for the conversation.
    static func agID(_ raw:String)->UUID? {
        guard let url=URLComponents(string:raw),["http","https"].contains(url.scheme),
              ["127.0.0.1","localhost","::1","[::1]"].contains(url.host),
              url.user==nil,url.password==nil else {return nil}
        let parts=url.path.split(separator:"/")
        guard parts.count==2,parts[0]=="c" else {return nil}
        return UUID(uuidString:String(parts[1]))
    }
    private static func agURL(_ element:AXUIElement)->UUID? {
        for key in [kAXURLAttribute,kAXDocumentAttribute] {
            let data=attr(element,key)
            if let raw=(data as? URL)?.absoluteString ?? data as? String,let id=agID(raw){return id}
        }
        return nil
    }
    private struct AGPage {
        var current:UUID?
        var sidebar=false
        var toggle=[AXUIElement]()
        var links=[AXUIElement]()
        var complete=true
    }
    // Only inspect the shell of the web view and the conversation links in its sidebar.
    // Skip all message, composer, document and menu subtrees.
    private static func agPage(_ window:AXUIElement,_ wanted:UUID)->AGPage {
        var page=AGPage()
        var queue=[(window,0,false,false)],seen=Set<AXUIElement>(),i=0
        let end=ProcessInfo.processInfo.systemUptime+0.55
        while i<queue.count {
            guard i<1000,ProcessInfo.processInfo.systemUptime<end else {page.complete=false;break}
            let (node,depth,inside,web)=queue[i];i+=1
            guard seen.insert(node).inserted,let role=attr(node,kAXRoleAttribute) as? String else {continue}
            if role=="AXWebArea" {
                if let id=agURL(node) {page.current=id}
            }
            if role=="AXLink" {
                if inside && agURL(node)==wanted {page.links.append(node)}
                continue
            }
            if web && !inside && role=="AXButton" && depth<=10 {
                let labels=[kAXTitleAttribute,kAXDescriptionAttribute].compactMap{attr(node,$0) as? String}
                if labels.contains(where:{["切换侧边栏","toggle sidebar","显示侧边栏","show sidebar"].contains($0.lowercased())}) {
                    page.toggle.append(node)
                }
                continue
            }
            guard ["AXWindow","AXWebArea","AXGroup","AXSplitGroup","AXScrollArea","AXList","AXOutline","AXRow","AXCell"].contains(role) else {continue}
            var nav=inside
            if web && !inside && role=="AXGroup" {
                let labels=[kAXDescriptionAttribute,kAXTitleAttribute,kAXIdentifierAttribute].compactMap{attr(node,$0) as? String}
                nav=labels.contains{["sidebar","侧边栏","会话列表","conversation-list"].contains($0.lowercased())}
                if nav {page.sidebar=true}
                if !nav && depth>=10 {continue}
            }
            if let kids=attr(node,kAXChildrenAttribute) as? [AXUIElement] {
                // Native wrapper depth varies across releases. Count from the web root.
                let root=role=="AXWebArea"
                queue+=kids.map{($0,root ? 1 : depth+1,nav,root || web)}
            }
        }
        return page
    }
    @MainActor private static func revealAG(_ job:Job,in app:NSRunningApplication) async ->JumpResult {
        guard let wanted=job.conversationID,AIProgram.identify(app.bundleIdentifier) == .antigravity,
              !Task.isCancelled,!app.isTerminated else {return .unavailable}
        _=restore(job,in:app)
        var expanded=false,pressed=false,wasActive=false,reopened=false
        for delay:UInt64 in [70,120,190,260,360,500,650,800] {
            try? await Task.sleep(nanoseconds:delay*1_000_000)
            guard !Task.isCancelled,!app.isTerminated else {return .unavailable}
            if wasActive && !app.isActive {return .unavailable}
            if !reopened && (!app.isActive || !DeepSeekNavigation.visible(app)),delay>=120,let path=app.bundleURL {
                reopened=true
                let config=NSWorkspace.OpenConfiguration()
                config.activates=true;config.createsNewApplicationInstance=false;config.promptsUserIfNeeded=false
                _=try? await NSWorkspace.shared.openApplication(at:path,configuration:config)
                continue
            }
            guard app.isActive else {continue}
            wasActive=true
            guard AXIsProcessTrusted() else {return .windowOnly}
            let windows=appWindows(app)
            if windows.count==1 && attr(windows[0],kAXMinimizedAttribute) as? Bool == true {raise(windows[0]);continue}
            let pages=windows.map{($0,agPage($0,wanted))}
            guard !Task.isCancelled,app.isActive else {return .unavailable}
            let showing=pages.filter{$0.1.current==wanted}
            if showing.count==1,let window=showing.first?.0 {
                if attr(window,kAXMinimizedAttribute) as? Bool == true || (windows.count>1 && attr(window,kAXMainAttribute) as? Bool != true) {raise(window);continue}
                if DeepSeekNavigation.visible(app) {return .located}
            }
            if pressed || pages.isEmpty || !pages.allSatisfy({$0.1.complete}) {continue}
            let matches=pages.filter{!$0.1.links.isEmpty}
            if matches.count==1,let pair=matches.first,pair.1.links.count==1,let node=pair.1.links.first {
                if attr(pair.0,kAXMinimizedAttribute) as? Bool == true || (windows.count>1 && attr(pair.0,kAXMainAttribute) as? Bool != true){raise(pair.0);continue}
                guard agURL(node)==wanted,app.isActive,!Task.isCancelled else {return .windowOnly}
                pressed=AXUIElementPerformAction(node,kAXPressAction as CFString) == .success
            } else if !expanded,delay>=120,pages.count==1,let page=pages.first?.1,!page.sidebar,
                      page.toggle.count==1,let toggle=page.toggle.first {
                expanded=true
                _=AXUIElementPerformAction(toggle,kAXPressAction as CFString)
            }
        }
        return app.isActive && DeepSeekNavigation.visible(app) ? .windowOnly : .unavailable
    }
    @MainActor static func reveal(_ job:Job,in app:NSRunningApplication,alreadyVisible:Bool=false) async -> JumpResult {
        if job.turnApp == .antigravity {return await revealAG(job,in:app)}
        guard !Task.isCancelled,alreadyVisible || restore(job,in:app) else {return .unavailable}
        // Dock 还原时辅助功能树可能暂时为空。只重试读取，绝不重复按侧栏。
        var wasActive=alreadyVisible
        for delay:UInt64 in [100,180,320] {
            try? await Task.sleep(nanoseconds:delay*1_000_000)
            guard !Task.isCancelled,!app.isTerminated else {return .unavailable}
            if !app.isActive {
                if wasActive {return .unavailable}
                continue
            }
            wasActive=true
            if job.program=="Muse" && job.displayName.hasPrefix("对话 · ") {break}
            guard let (node,window)=destination(job,in:app) else {continue}
            guard !Task.isCancelled,app.isActive else {return .unavailable}
            raise(window)
            if attr(node,kAXSelectedAttribute) as? Bool == true,
               attr(window,kAXMinimizedAttribute) as? Bool != true {return .located}
            guard AXUIElementPerformAction(node,kAXPressAction as CFString) == .success ||
                AXUIElementSetAttributeValue(node,kAXSelectedAttribute as CFString,kCFBooleanTrue) == .success else {break}
            for wait:UInt64 in [100,240] {
                try? await Task.sleep(nanoseconds:wait*1_000_000)
                guard !Task.isCancelled,app.isActive else {return .unavailable}
                guard attr(window,kAXMinimizedAttribute) as? Bool != true else {continue}
                if attr(node,kAXSelectedAttribute) as? Bool == true {return .located}
                if job.turnApp == .dsh,TaskSelection.read(pid:app.processIdentifier,program:job.program)?.match([job]) != nil {
                    return .located
                }
                if app.bundleIdentifier==MuseSignals.bundle {
                    let watch=Watch(kind:.program,name:"Muse",bundleID:MuseSignals.bundle,scanNative:true)
                    let scan=ProgressReader.read(app.processIdentifier,watch:watch)
                    if scan.complete,let name=scan.chatNames["generation/"+String(CFHash(window))],namesMatch(job,name) {
                        return .located
                    }
                }
            }
            break
        }
        guard app.isActive,appWindows(app).contains(where:{attr($0,kAXMinimizedAttribute) as? Bool != true}) else {
            return .unavailable
        }
        return .windowOnly
    }
}
