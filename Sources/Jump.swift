// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit

extension Store {
    func target(_ job:Job)->JobTarget {
        if let origin=job.origin {return .codex(origin)}
        if DeepSeekNavigation.accepts(job) {return .deepSeek(job)}
        if let pid=job.nativePID,let launch=job.nativeLaunch,let app=NSRunningApplication(processIdentifier:pid),
           let date=app.launchDate,abs(date.timeIntervalSince1970-launch)<0.01,!app.isTerminated,
           let known=AIProgram.identify(app.bundleIdentifier),known.name==job.program {
            return .conversation(app,job)
        }
        if let app=job.turnApp {
            let ids=app == .antigravity ? [app.rawValue,"com.antigravity.hans.wrapper.antigravity"] : [app.rawValue]
            if let current=ids.flatMap({NSRunningApplication.runningApplications(withBundleIdentifier:$0)}).first(where:{!$0.isTerminated}) {
                return .conversation(current,job)
            }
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
            navigationHint=result == .details ? "暂无可用入口" : "未打开原任务"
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
            if result == .windowOnly && job.isConversation && !accessOK {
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
            jumpFailure="未能打开原任务，请重试。"
            return .details
        }
    }
}

struct JobDetail:View {
    @ObservedObject var store:Store
    let initial:Job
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
                    if case .details=store.target(job) { EmptyView() } else {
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
            }.padding(.horizontal,11).padding(.bottom,12)
        }
    }
}
