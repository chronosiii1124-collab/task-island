import SwiftUI
import AppKit

enum PeekMode {
    case closed, hovering, pinned
    mutating func enter() { if self == .closed {self = .hovering} }
    mutating func leave() { if self == .hovering {self = .closed} }
    mutating func tap() { self = self == .pinned ? .closed : .pinned }
}

enum StripGeometry {
    static let compact=CGSize(width:234,height:40)
    static let row:CGFloat = 42
    static let width:CGFloat = 408
    static let header:CGFloat = 34
    static let limit:CGFloat = 278
}

// AppKit 的 Y 轴向上。先试上方，刚好贴到可用区域顶边仍然向上。
struct PopupPlacement {
    let upward:Bool
    let frame:NSRect
    init(anchor:NSRect,visible:NSRect,size:CGSize,gap:CGFloat) {
        let bounds=visible
        let width=min(size.width,bounds.width)
        let x=anchor.midX-width/2
        let upperEdge=max(bounds.minY,anchor.maxY+gap)
        let lowerEdge=min(bounds.maxY,anchor.minY-gap)
        let above=max(0,bounds.maxY-upperEdge)
        let below=max(0,lowerEdge-bounds.minY)
        // 极矮的显示区域中，下方连一行任务都放不下时，选择空间较大的一侧滚动。
        let cramped=below<min(size.height,130) && above>below
        upward = above>=size.height || cramped
        let height=min(size.height,upward ? above : below)
        frame=NSRect(x:min(max(x,bounds.minX),bounds.maxX-width),
                     y:upward ? upperEdge : lowerEdge-height,width:width,height:height)
    }
}

struct PopupOpening:Equatable {
    var upward=false
    var serial=0
    mutating func start(upward:Bool) {self.upward=upward;serial+=1}
}

private struct CompletionMark:View {
    @Environment(\.accessibilityReduceMotion) var reduced
    @HoverFlag private var drawn:CGFloat=0
    var body:some View {
        let progress:CGFloat = reduced ? 1 : drawn
        ZStack {
            Circle().fill(mint.opacity(0.13))
            Circle().stroke(mint.opacity(0.5*(1-progress)),lineWidth:1.5).scaleEffect(1+progress*0.55)
            Path { path in
                path.move(to:CGPoint(x:9,y:17))
                path.addLine(to:CGPoint(x:14,y:22))
                path.addLine(to:CGPoint(x:24,y:11))
            }.trim(from:0,to:progress).stroke(mint,style:StrokeStyle(lineWidth:2.6,lineCap:.round,lineJoin:.round))
        }.frame(width:34,height:34)
        .task {
            guard !reduced else {return}
            try? await Task.sleep(nanoseconds:160_000_000)
            guard !Task.isCancelled else {return}
            let start=ProcessInfo.processInfo.systemUptime
            while !Task.isCancelled {
                let t=min(1,(ProcessInfo.processInfo.systemUptime-start)/0.42)
                drawn=CGFloat(t*(2-t))
                if t>=1 {break}
                try? await Task.sleep(nanoseconds:16_000_000)
            }
        }
    }
}

struct PeekPlan {
    fileprivate(set) var groups:[ProgramGroup]
    let folded:Set<String>
    static let titleWidth:CGFloat=290
    static let dismissWidth:CGFloat=22
    static func titleWidth(for job:Job)->CGFloat {titleWidth - (job.canDismissPending ? dismissWidth : 0)}
    static let font=NSFont.systemFont(ofSize:11.5,weight:.medium)
    let repeated:Set<String>
    private var tieBreak=[String:Int]()
    init(groups:[ProgramGroup],folded:Set<String>) {
        self.groups=groups
        self.folded=folded
        var duplicates=Set<String>()
        for group in groups {
            let titles=Dictionary(grouping:group.jobs,by:\.listTitle)
            for matches in titles.values where matches.count>1 {duplicates.formUnion(matches.map(\.id))}
            guard group.name=="Orca" else {continue}
            // A card can hide the project or truncate a long title. Keep its badge in the list too.
            let cards=Dictionary(grouping:group.jobs,by:{$0.islandTitle.prefix(24)})
            for matches in cards.values where matches.count>1 {duplicates.formUnion(matches.map(\.id))}
            let marked=group.jobs.filter{duplicates.contains($0.id)}
            for same in Dictionary(grouping:marked,by:\.code).values where same.count>1 {
                for (i,row) in same.sorted(by:{$0.runKey<$1.runKey}).enumerated() {tieBreak[row.runKey]=i+1}
            }
        }
        repeated=duplicates
    }
    func badge(_ job:Job)->String? {
        guard repeated.contains(job.id) else {return nil}
        if let n=tieBreak[job.runKey] {return job.code+" · "+String(n)}
        return job.program=="Muse" ? job.startClock : job.code
    }
    func caption(_ job:Job)->String {
        let title=job.listTitle
        guard let tag=badge(job) else {return title}
        if job.program=="Orca" && title.contains(job.code) {
            return title.replacingOccurrences(of:job.code,with:tag)
        }
        return title+"  "+tag
    }
    func height(for job:Job)->CGFloat {
        let bounds=(caption(job) as NSString).boundingRect(
            with:CGSize(width:Self.titleWidth(for:job),height:CGFloat.greatestFiniteMagnitude),
            options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:Self.font])
        return max(StripGeometry.row,ceil(bounds.height)+11) + (job.showsBar ? 5 : 0)
    }
    var size:CGSize {
        var h:CGFloat=12 + StripGeometry.header*CGFloat(max(1,groups.count)) + CGFloat(max(0,groups.count-1))
        for group in groups where !folded.contains(group.name) {
            for job in group.jobs {
                if h>=StripGeometry.limit {break}
                h+=height(for:job)
            }
        }
        return CGSize(width:StripGeometry.width,height:min(StripGeometry.limit,h))
    }
}

private extension Job {
    var showsBar:Bool {phase == .running && percent != nil}
}

// 已加入的软件使用本机图标；项目和脚本没有安装信息时用相应的系统符号。
struct ProgramIcon:View {
    let group:ProgramGroup
    private static let cache=NSCache<NSString,NSImage>()
    private var icon:NSImage? {
        let identifiers=["Antigravity":"com.google.antigravity","Codex":"com.openai.codex","终端":"com.apple.Terminal","DeepSeek Harness":"com.deepseek.dsh"]
        guard let id=group.bundle ?? identifiers[group.name] else {return nil}
        if let cached=Self.cache.object(forKey:id as NSString) {return cached}
        guard let url=NSWorkspace.shared.urlForApplication(withBundleIdentifier:id) else {return nil}
        let image=NSWorkspace.shared.icon(forFile:url.path)
        Self.cache.setObject(image,forKey:id as NSString)
        return image
    }
    private var symbol:String {
        switch group.name {
        case "Codex","DeepSeek Harness","Antigravity","Visual Studio Code":return "chevron.left.forwardslash.chevron.right"
        case "终端","iTerm2":return "terminal"
        case "手动":return "pencil"
        case "体验":return "timer"
        case "Safari","Google Chrome":return "globe"
        default:return "macwindow"
        }
    }
    var body:some View {
        if let icon {
            Image(nsImage:icon).resizable().scaledToFit().frame(width:18,height:18)
        } else {
            Image(systemName:symbol).font(.system(size:10,weight:.medium))
                .foregroundStyle(accent).frame(width:18,height:18)
                .background(accent.opacity(0.13),in:RoundedRectangle(cornerRadius:5))
        }
    }
}

struct CleanResults:View {
    @ObservedObject var store:Store
    let name:String
    var body:some View {
        let count=store.visibleJobs.filter{$0.program==name && $0.phase.result}.count
        if count>0 {
            Button {store.clearFinished(name)} label:{
                Text("清理").font(.system(size:10.5,weight:.medium)).foregroundStyle(accent)
                    .fixedSize().padding(.horizontal,5).frame(height:22).contentShape(Rectangle())
            }.buttonStyle(IslandRowStyle(radius:6))
                .accessibilityLabel("清理"+name+"已结束任务")
                .help("隐藏 "+name+" 的 \(count) 条已完成、失败或已停止记录。保留运行和待确认任务，不删除原对话。")
        }
    }
}

extension ProgramGroup {
    var idleCaption:String {
        let detail=state ?? ""
        if detail.contains("不可读") || detail.contains("不完整") {return "暂不可读"}
        if detail.contains("需") && detail.contains("权限") {return "需授权"}
        if detail.contains("未运行") {return "未启动"}
        if detail.contains("未匹配") || detail.contains("先选择") {return "待匹配"}
        return "空闲"
    }
}
private struct PeekHeader:View {
    let group:ProgramGroup
    let folded:Bool
    let toggle:()->Void
    var body:some View {
        let idle=group.jobs.isEmpty
        Button(action:toggle) {
            HStack(spacing:6) {
                ProgramIcon(group:group)
                Text(group.name).font(.system(size:12,weight:.semibold))
                    .lineLimit(1).minimumScaleFactor(0.88)
                Spacer(minLength:0)
                if idle {
                    Text(group.idleCaption).foregroundStyle(sub)
                } else {
                    if !folded && group.running>0 {
                        Text("\(group.running) 项进行中").foregroundStyle(accent).monospacedDigit().fixedSize()
                    }
                    if folded {
                        ViewThatFits(in:.horizontal) {
                            Text(group.counts).fixedSize()
                            Text("\(group.jobs.count) 项")
                        }.foregroundStyle(sub).monospacedDigit()
                    }
                    Image(systemName:folded ? "chevron.right" : "chevron.down")
                        .font(.system(size:9,weight:.semibold)).foregroundStyle(sub).frame(width:10)
                }
            }.font(.system(size:10.5)).foregroundStyle(ink).padding(.horizontal,7)
             .frame(height:StripGeometry.header).contentShape(Rectangle())
        }.buttonStyle(IslandRowStyle(radius:7)).disabled(idle)
         .help(idle ? group.state ?? group.idleCaption : (folded ? "展开" : "收起")+group.name+" 的任务")
    }
}

struct PeekRow:View {
    let job:Job
    let caption:String
    let rowHeight:CGFloat
    @ObservedObject var store:Store
    var tint:Color {job.phase.tint}
    var body:some View {
        HStack(spacing:0) {
            openTask
            if job.canDismissPending && !store.hasViewed(job) {
                Button {store.dismissPending(job)} label:{
                    Image(systemName:"xmark.circle.fill")
                        .font(.system(size:13)).foregroundStyle(sub)
                        .frame(width:PeekPlan.dismissWidth,height:StripGeometry.row)
                        .contentShape(Rectangle())
                }.buttonStyle(IslandRowStyle(radius:6))
                 .accessibilityLabel("移除此条提醒，"+caption)
                 .help("移除此条提醒，不会取消原任务或删除对话")
            }
        }
    }
    private var openTask:some View {
        Button {store.openFromIsland(job)} label:{
            HStack(spacing:6) {
                Image(systemName:job.statusSymbol).font(.system(size:11,weight:.medium))
                    .foregroundStyle(tint).frame(width:12)
                VStack(alignment:.leading,spacing:4) {
                    Text(caption).font(Font(PeekPlan.font)).foregroundStyle(ink)
                        .multilineTextAlignment(.leading).fixedSize(horizontal:false,vertical:true)
                    if job.showsBar {ThinBar(percent:job.percent,color:tint)}
                }.frame(width:PeekPlan.titleWidth(for:job),alignment:.leading)
                Text(job.runningWithQuestion ? "进行中\n待确认" : job.status).multilineTextAlignment(.trailing).font(.system(size:11,weight:.medium)).foregroundStyle(tint)
                    .monospacedDigit().frame(width:46,alignment:.trailing)
            }.padding(.horizontal,7).frame(minHeight:rowHeight).contentShape(Rectangle())
        }.buttonStyle(IslandRowStyle(radius:7))
         .accessibilityHint("打开原任务")
    }
}

private typealias HoverFlag<Value> = SwiftUI.State<Value>
struct IslandRowStyle:ButtonStyle {
    let radius:CGFloat
    @HoverFlag private var inside=false
    func makeBody(configuration:Configuration)->some View {
        configuration.label.background(Color.white
            .opacity(configuration.isPressed ? 0.14 : (inside ? 0.08 : 0)),in:RoundedRectangle(cornerRadius:radius))
            .onHover{ inside=$0 }
    }
}

struct PeekStrip:View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @ObservedObject var store:Store
    var shownPlan:PeekPlan?=nil
    var joined=false
    var body:some View {
        let plan=shownPlan ?? store.peekPlan
        ScrollView(.vertical) {
            LazyVStack(spacing:0) {
                if store.usage.enabled {
                    Button {store.usage.show?(nil)} label:{
                        HStack(spacing:5){
                            Image(systemName:"chart.xyaxis.line").foregroundStyle(mint)
                            Text(store.usage.listTitle).foregroundStyle(ink).lineLimit(1)
                            Spacer(minLength:3)
                            Text("用量中心 ↗").foregroundStyle(mint)
                        }.font(.system(size:11,weight:.medium)).padding(.horizontal,7).frame(height:29)
                         .background(mint.opacity(0.08),in:RoundedRectangle(cornerRadius:7)).contentShape(Rectangle())
                    }.buttonStyle(IslandRowStyle(radius:7))
                }
                if plan.groups.isEmpty {
                    HStack {
                        Text(store.error.isEmpty ? store.emptyText : "协作记录暂时不可读")
                        Spacer()
                        Text("右键查看菜单").font(.system(size:10.5)).foregroundStyle(sub)
                    }.font(.system(size:12)).padding(.horizontal,7).frame(height:StripGeometry.header)
                }
                ForEach(plan.groups) { group in
                    let folded=plan.folded.contains(group.name)
                    if group.id != plan.groups.first?.id {
                        Rectangle().fill(.white.opacity(0.13)).frame(height:1).padding(.horizontal,7)
                    }
                    HStack(spacing:0) {
                        PeekHeader(group:group,folded:folded){store.togglePeekGroup(group.name)}
                        CleanResults(store:store,name:group.name)
                    }
                    if !folded {
                        ForEach(group.jobs) {job in
                            PeekRow(job:job,caption:plan.caption(job),rowHeight:plan.height(for:job),store:store)
                            if let row=store.usage.task(job) {
                                UsageInline(controller:store.usage,task:row).padding(.leading,25).padding(.trailing,7)
                            }
                        }
                    }
                }
            }
        }.scrollIndicators(.never).scrollBounceBehavior(.basedOnSize)
         .padding(6).frame(width:StripGeometry.width)
         .padding(store.peekOpening.upward ? .bottom : .top,joined ? StripGeometry.compact.height : 0)
         .background(islandBase.opacity(reduceTransparency ? 1 : store.panelOpacity),in:RoundedRectangle(cornerRadius:22))
         .overlay(RoundedRectangle(cornerRadius:22).strokeBorder(.white.opacity(0.13),lineWidth:0.8).allowsHitTesting(false))

         .preferredColorScheme(.dark)
    }
}

// activeAlways 使光标在其他应用工作时也能触发展开，无需激活任务岛。
final class HoverHost<Content:View>:NSHostingView<Content> {
    var hover:((Bool)->Void)?
    private var region:NSTrackingArea?
    override func acceptsFirstMouse(for event:NSEvent?)->Bool {true}
    override func updateTrackingAreas(){
        super.updateTrackingAreas()
        guard region==nil else {return}
        let area=NSTrackingArea(rect:.zero,options:[.activeAlways,.inVisibleRect,.mouseEnteredAndExited],owner:self,userInfo:nil)
        addTrackingArea(area)
        region=area
    }
    override func mouseEntered(with event:NSEvent){
        if event.trackingArea === region {hover?(true)} else {super.mouseEntered(with:event)}
    }
    override func mouseExited(with event:NSEvent){
        if event.trackingArea === region {hover?(false)} else {super.mouseExited(with:event)}
    }
}

// 灵动岛、任务列表和菜单栏复用相同的原生菜单。
final class IslandActions:NSObject {
    let menu=NSMenu()
    private let settings:()->Void
    private let quit:()->Void
    private let usage:(()->Void)?
    init(settings:@escaping ()->Void,quit:@escaping ()->Void,usage:(()->Void)?=nil) {
        self.usage=usage
        self.settings=settings
        self.quit=quit
        super.init()
        func item(_ title:String,_ icon:String,_ action:Selector) {
            let entry=menu.addItem(withTitle:title,action:action,keyEquivalent:"")
            entry.target=self
            entry.image=NSImage(systemSymbolName:icon,accessibilityDescription:nil)
            // macOS 27 默认可能隐藏菜单图标，显式保留这两项。
            #if compiler(>=6.4)
            if #available(macOS 27.0,*) {entry.preferredImageVisibility = .visible}
            #endif
        }
        if usage != nil {item("用量中心…","chart.xyaxis.line",#selector(openUsage))}
        item("设置…","gearshape",#selector(openSettings))
        menu.addItem(.separator())
        item("退出任务岛","power",#selector(quitApp))
    }
    @objc private func openUsage(){usage?()}
    @objc private func openSettings() {settings()}
    @objc private func quitApp() {quit()}
}

class IslandPanel:NSPanel {
    override var canBecomeKey:Bool {false}
    var contextRequested:((NSEvent)->Void)?
    private var controlClick=false

    override func sendEvent(_ event:NSEvent) {
        if event.type == .leftMouseDown {controlClick=event.modifierFlags.contains(.control)}
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && controlClick) {
            contextRequested?(event)
            return
        }
        if event.type == .rightMouseUp || (controlClick && [.leftMouseDragged,.leftMouseUp].contains(event.type)) {return}
        handle(event)
    }
    func handle(_ event:NSEvent) {super.sendEvent(event)}
}

final class PetPanel:IslandPanel {
    var tapped:(()->Void)?
    var dragged:(()->Void)?
    var moved=false
    var initial=NSPoint.zero
    var origin=NSPoint.zero
    override func handle(_ event:NSEvent) {
        switch event.type {
        case .leftMouseDown:
            moved=false
            initial=NSEvent.mouseLocation
            origin=frame.origin
        case .leftMouseDragged:
            let p=NSEvent.mouseLocation
            if hypot(p.x-initial.x,p.y-initial.y)>3 {moved=true}
            if moved {
                let point=NSPoint(x:origin.x+p.x-initial.x,y:origin.y+p.y-initial.y)
                setFrameOrigin(point)
                dragged?()
            }
        case .leftMouseUp:
            if moved {
                clamp()
                moved=false
                dragged?()
                UserDefaults.standard.set(NSStringFromPoint(frame.origin),forKey:"petOrigin")
            } else { tapped?() }
        default: super.handle(event)
        }
    }
    func clamp(){
        if let bounds=(screen ?? NSScreen.main)?.visibleFrame {
            setFrameOrigin(NSPoint(x:min(max(frame.minX,bounds.minX),bounds.maxX-frame.width),
                                   y:min(max(frame.minY,bounds.minY),bounds.maxY-frame.height)))
        }
    }
}

// 选择与完成共用原有悬浮层。任务行和提示均单击跳转，不经过详情页。
private extension Job {
    var shortProgram:String {
        if id.hasPrefix("orca-agi-") {return "Orca · 反重力"}
        switch program {
        case "Antigravity":return "反重力"
        case "DeepSeek Harness":return "DeepSeek"
        default:return program
        }
    }
    var islandProgram:String {
        guard let model=modelName,model.caseInsensitiveCompare(shortProgram) != .orderedSame else {return shortProgram}
        return shortProgram+" · "+model
    }
    func textHeight(width:CGFloat)->CGFloat {
        let rect=(islandTitle as NSString).boundingRect(with:CGSize(width:width,height:.greatestFiniteMagnitude),
            options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:[.font:NSFont.systemFont(ofSize:13,weight:.semibold)])
        return ceil(rect.height)
    }
    var toastHeight:CGFloat {
        if phase == .done {return 106}
        if needsInput {return 42+max(18,min(40,textHeight(width:198)))}
        let timerWidth=(clock(updated) as NSString).size(withAttributes:[.font:NSFont.monospacedDigitSystemFont(ofSize:10.5,weight:.regular)]).width
        return 40+max(18,min(55,textHeight(width:208-ceil(timerWidth))))
    }
}

extension Store {
    var islandList:PeekPlan {
        var plan=peekPlan
        guard let result=islandAnnouncement else {return plan}
        let groups=plan.groups.compactMap{ group -> ProgramGroup? in
            guard group.name==result.program else {return group}
            let rest=group.jobs.filter{$0.runKey != result.runKey}
            return rest.isEmpty ? nil : ProgramGroup(name:group.name,jobs:rest,state:group.state,bundle:group.bundle)
        }
        plan.groups=groups // Keep disambiguators even when one row moves to the card.
        return plan
    }
    var islandSize:CGSize {
        let resultHeight=islandAnnouncement?.toastHeight ?? (usageNotice != nil ? 54:0)
        let content:CGFloat
        if expanded {
            let list=islandList
            let extra:CGFloat=usage.enabled ? 29+20*CGFloat(list.groups.filter{!list.folded.contains($0.name)}.flatMap(\.jobs).filter{usage.task($0) != nil}.count):0
            content=islandAnnouncement != nil && list.groups.isEmpty ? 0 : list.size.height+extra
        } else {content=0}
        let gap:CGFloat=(content>0 && resultHeight>0) ? 4 : 0
        let height=resultHeight+gap+content
        return CGSize(width:StripGeometry.width,height:min(usage.enabled ? 300:StripGeometry.limit,height))
    }
}

private struct IslandAnnouncement:View {
    @ObservedObject var store:Store
    @Environment(\.accessibilityReduceTransparency) private var opaque
    let job:Job
    var body:some View {
        Button {store.openFromIsland(job)} label:{
            VStack(alignment:.leading,spacing:6) {
                HStack(spacing:5) {
                    if job.phase == .done {CompletionMark()} else {
                    Image(systemName:job.needsInput ? "questionmark.circle.fill" : job.statusSymbol)
                        .foregroundStyle(job.phase.tint)
                    }
                    if job.program=="Orca",let badge=store.peekPlan.badge(job) {
                        Text(badge).monospacedDigit().foregroundStyle(ink).fixedSize()
                    }
                    Text(job.needsInput ? job.shortProgram : job.islandProgram).foregroundStyle(sub).lineLimit(1).minimumScaleFactor(0.85)
                    Spacer(minLength:4)
                    Text(job.phaseLabel).foregroundStyle(job.phase.tint).fontWeight(job.needsInput ? .semibold : .medium).fixedSize()
                }.font(.system(size:11,weight:.medium))
                HStack(alignment:.firstTextBaseline,spacing:6) {
                    Text(job.islandTitle).foregroundStyle(ink).font(.system(size:13,weight:.semibold))
                        .lineLimit(job.needsInput ? 2 : 3).multilineTextAlignment(.leading)
                    Spacer(minLength:0)
                    if job.needsInput {
                        Image(systemName:"arrow.up.right").font(.system(size:11,weight:.semibold))
                            .foregroundStyle(amber).accessibilityHidden(true)
                    } else {
                        Text(job.clock(store.now)).font(.system(size:10.5)).monospacedDigit()
                            .foregroundStyle(sub).fixedSize()
                    }
                }
            }.padding(.horizontal,13).frame(height:job.toastHeight).contentShape(Rectangle())
        }.buttonStyle(IslandRowStyle(radius:15))
         .background(islandBase.opacity(opaque ? 1 : max(0.72,store.panelOpacity)),in:RoundedRectangle(cornerRadius:22))
         .overlay(RoundedRectangle(cornerRadius:22).strokeBorder(job.needsInput ? amber.opacity(0.56) : Color.white.opacity(0.15),lineWidth:0.8).allowsHitTesting(false))
         .help(job.islandTitle)
         .accessibilityHint("打开原任务")
         .preferredColorScheme(.dark)
    }
}

struct IslandSurface:View {
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var visible:Bool {store.expanded || store.islandAnnouncement != nil || store.usageNotice != nil}
    @ObservedObject var store:Store
    var body:some View {
        let pivot:UnitPoint=store.peekOpening.upward ? .bottom : .top
        ZStack {
          if visible {
        VStack(spacing:4) {
            if let job=store.islandAnnouncement {
                IslandAnnouncement(store:store,job:job).id(job.openedKey)
            } else if let notice=store.usageNotice {
                UsageToast(controller:store.usage,notice:notice)
            }
            if store.expanded && (store.islandAnnouncement==nil || !store.islandList.groups.isEmpty) {
                PeekStrip(store:store,shownPlan:store.islandList,joined:store.islandAnnouncement==nil && store.usageNotice==nil)
            }
        }.frame(width:store.islandAnnouncement?.phase == .done && !store.expanded ? 372 : StripGeometry.width)
          .transition(.scale(scale:0.57,anchor:pivot).combined(with:.opacity))
          }
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
         .animation(reduced ? nil : (visible ? .spring(duration:0.54,bounce:0.17) : .easeInOut(duration:0.32)),value:visible)
    }
}
