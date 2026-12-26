import SwiftUI
import AppKit

extension Store {
    func target(_ job:Job)->JobTarget {
        if let web=pages[job.id],let url=JobTarget.website(web) {return .page(url)}
        if let origin=job.origin {
            if job.turnApp == .orca || job.program=="Orca" {return .orca(origin,job.orcaSession)}
            return .codex(origin)
        }
        if DeepSeekNavigation.accepts(job) {return .deepSeek(job)}
        if let app=job.turnApp {
            let ids=app == .antigravity ? [app.rawValue,"com.antigravity.hans.wrapper.antigravity"] : [app.rawValue]
            if let current=ids.flatMap({NSRunningApplication.runningApplications(withBundleIdentifier:$0)}).first(where:{!$0.isTerminated}) {
                return .conversation(current,job)
            }
        }
        if job.source=="Skill",let id=watches.first(where:{$0.kind == .program && $0.enabled && $0.name==job.program})?.bundleID,
           let app=NSRunningApplication.runningApplications(withBundleIdentifier:id).first {return .application(app)}
        let watch=watches.first(where:{$0.id==job.id && $0.kind == .app})
        if let pid=job.nativePID ?? watch?.pid,let originalDate=job.nativeLaunch ?? watch?.launched,
           let current=NSRunningApplication(processIdentifier:pid),
           let date=current.launchDate,abs(date.timeIntervalSince1970-originalDate)<0.01,
           !current.isTerminated {
            if current.bundleIdentifier==MuseSignals.bundle {return .conversation(current,job)}
            return .application(current)
        }
        return .details
    }
    func jumpLabel(_ job:Job)->String {target(job).label}
    func detail(_ job:Job,acknowledge:Bool=true) {
        jumpFailure=nil;selected=job;tab=3
        if acknowledge {markViewed(job)}
    }

    // 仅在确实需要展示本地详情时打开设置。窗口已恢复和会话已定位是两种结果。
    enum Presentation {case source, hint, details}
    func route(_ job:Job,result:JumpResult,fromIsland:Bool=false) -> Presentation {
        navigationHint=nil
        if fromIsland && (result == .failed || result == .details) {
            if result == .details && job.phase.result && !job.isConversation && job.nativePID==nil &&
                !job.id.hasPrefix("hub-") && job.origin==nil && job.source != "Skill" {
                markViewed(job)
                return .source
            }
            navigationHint=job.program=="Orca" ? "未定位 Orca 对话" : (result == .details ? "暂无可用入口" : "未打开原任务")
            return .hint
        }
        switch result {
        case .located:
            jumpFailure=nil
            markViewed(job)
            leaveViewedDetail()
            return .source
        case .requested:
            navigationHint="已请求打开，待确认"
            return .hint
        case .windowOnly,.unavailable:
            if result == .windowOnly && (job.turnApp == .dsh || job.turnApp == .antigravity) && !accessOK {
                navigationHint="定位需授权"
            } else {
                navigationHint=result == .windowOnly ? "未定位对话" : "未打开窗口"
            }
            return .hint
        case .details:
            if job.turnApp != nil || job.program=="Muse" {
                navigationHint="未找到原窗口"
                return .hint
            }
            let appWatch=job.turnApp != nil || job.nativePID != nil || watches.contains{$0.id==job.id && $0.kind == .app}
            let needsSource=appWatch || job.id.hasPrefix("hub-")
            detail(job,acknowledge:!needsSource)
            if needsSource {
                jumpFailure=appWatch ? "原进程已结束或无法定位。" : "这条记录没有关联原会话。"
            }
            return .details
        case .failed:
            detail(job,acknowledge:false)
            jumpFailure=job.program=="Orca" ? "请打开 Orca 后重试。对话已清除或编号无法确认时不会跳转。" : "未能打开原任务，请重试。"
            return .details
        }
    }
}

private typealias EntryValue<T> = SwiftUI.State<T>
struct JobDetail:View {
    @ObservedObject var store:Store
    let initial:Job
    @EntryValue private var field=""
    @EntryValue private var note=""
    var job:Job {store.jobs.first(where:{$0.id==initial.id}) ?? initial}
    var body:some View {
        ScrollView {
            VStack(alignment:.leading,spacing:10){
                VStack(alignment:.leading,spacing:8) {
                    Text(job.displayName).font(.system(size:14,weight:.semibold)).textSelection(.enabled)
                    HStack {
                        Text(job.sourceCaption).foregroundStyle(sub)
                        Spacer()
                        Text(job.phaseLabel).foregroundStyle(job.phase.tint)
                    }
                    if job.phase == .running,let value=job.percent {
                        ThinBar(percent:value,color:accent)
                        Text("当前进度  \(value)%")
                    }
                    Divider()
                    LabeledContent("开始时间"){Text(Date(timeIntervalSince1970:job.start),format:.dateTime.month().day().hour().minute().second())}
                    LabeledContent("用时",value:job.clock(store.now))
                    if job.phase.result {LabeledContent("结束时间"){Text(Date(timeIntervalSince1970:job.updated),style:.time)}}
                    if let failure=store.jumpFailure {
                        Text(failure).font(.caption).foregroundStyle(amber)
                        if job.phase.result && !store.hasViewed(job) {
                            Button("标为已读并隐藏"){store.markViewed(job);store.leaveViewedDetail()}
                        }
                    }
                    if job.canDismissPending && !store.hasViewed(job) {
                        Button("移除此条提醒"){store.dismissPending(job)}
                            .help("只在任务岛内移除，不会取消原任务或删除对话。")
                    }
                    if case .details=store.target(job) {
                        if job.id.hasPrefix("hub-") {

                            Button("打开项目文件夹") {
                                let folder=Locations.workspace.appendingPathComponent(job.title)
                                guard folder.deletingLastPathComponent().standardizedFileURL.path==Locations.workspace.standardizedFileURL.path,
                                      (try? folder.resourceValues(forKeys:[.isDirectoryKey]))?.isDirectory==true else {note="找不到项目文件夹";return}
                                NSWorkspace.shared.open(folder)
                            }
                        }
                    } else {
                        Button(store.jumpFailure==nil ? store.jumpLabel(job) : "重试定位"){store.jump?(job,.settings)}.buttonStyle(Primary())
                        if case .deepSeek=store.target(job) {
                            Button("只打开 DeepSeek Harness") {
                                let panel=NSApp.keyWindow
                                Task { @MainActor in
                                    if await DeepSeekNavigation.openWindow() != nil {panel?.orderOut(nil)}
                                }
                            }
                        } else if case .conversation(let app,_)=store.target(job) {
                            Button("只打开 "+job.program){
                                let panel=NSApp.keyWindow
                                if ConversationNavigation.restore(job,in:app) {panel?.orderOut(nil)}
                            }
                        }
                    }
                }.card()
                VStack(alignment:.leading,spacing:9){
                    Text("关联任务网页").font(.headline)
                    Text("填入该任务的 HTTPS 页面，下次点击直接打开。链接仅保存在本机，请勿填入带密钥的地址。").hint()
                    TextField("https://…",text:$field).textFieldStyle(.roundedBorder)
                    HStack{
                        Button("保存链接"){
                            guard let url=JobTarget.website(field) else {note="请填写有效的 HTTPS 网页地址";return}
                            store.pages[job.id]=url.absoluteString
                            note="已关联，再点任务即可跳转"
                        }
                        if store.pages[job.id] != nil {
                            Button("解除关联"){store.pages[job.id]=nil;field="";note="已解除关联"}
                        }
                    }
                    if !note.isEmpty {Text(note).hint()}
                }.card()
            }.padding(.horizontal,11).padding(.bottom,12)
        }.onAppear {field=store.pages[initial.id] ?? ""}
    }
}
