// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit

typealias MeterState<T> = SwiftUI.State<T>
let meterMuted=Color(red:0.66,green:0.68,blue:0.75)
let meterBlue=Color(red:0.51,green:0.74,blue:1)
let meterPanel=Color(red:0.116,green:0.120,blue:0.155)
extension View {
    func meterCard(_ inset:CGFloat=16)->some View {
        padding(inset).frame(maxWidth:.infinity,alignment:.leading)
            .background(meterPanel,in:RoundedRectangle(cornerRadius:15,style:.continuous))
            .overlay(RoundedRectangle(cornerRadius:15,style:.continuous).strokeBorder(.white.opacity(0.065),lineWidth:0.8).allowsHitTesting(false))
    }
    func meterIcon(_ color:Color)->some View {
        font(.system(size:13,weight:.semibold)).foregroundStyle(color).frame(width:28,height:28)
            .background(color.opacity(0.11),in:RoundedRectangle(cornerRadius:8))
    }
    func meterLabel(_ color:Color=meterMuted)->some View {
        font(.system(size:11,weight:.medium)).foregroundStyle(color).lineLimit(1)
    }
}
struct UsageInline:View {
    @ObservedObject var controller:UsageController
    let task:UsageTask
    var body:some View {
        Button {controller.show?(task.id)} label:{
            HStack(spacing:4) {
                Text(task.family.total>0 ? UsageText.short(task.family.total)+" Token":"等待用量数据")
                    .monospacedDigit().foregroundStyle(mint).lineLimit(1)
                Spacer(minLength:0)
                if !task.children.isEmpty {Text("含 \(task.children.count) 代理").foregroundStyle(sub)}
                else if task.partial {Text("部分记录").foregroundStyle(amber)}
                else if case .observed(let a,let b)=controller.data.estimate(task) {
                    Text("估 "+UsageText.percent(b.used-a.used)).foregroundStyle(amber)
                        .help(a.label+"变化，低可信估算。其他设备和未选项目也可能消耗额度。")
                }
                Image(systemName:"chevron.right").font(.system(size:9,weight:.medium)).foregroundStyle(mint)
            }.font(.system(size:10.5,weight:.medium)).frame(height:20).contentShape(Rectangle())
        }.buttonStyle(IslandRowStyle(radius:5)).help("查看本轮用量，保留任务已读状态")
    }
}
struct UsageToast:View {
    @ObservedObject var controller:UsageController
    let notice:UsageNotice
    var body:some View {
        Button {controller.show?(notice.task)} label:{
            HStack(spacing:8) {
                Image(systemName:"chart.line.uptrend.xyaxis").meterIcon(amber)
                VStack(alignment:.leading,spacing:3) {
                    Text("用量提醒").meterLabel(amber)
                    Text(notice.text).font(.system(size:11.5,weight:.medium)).lineLimit(1).minimumScaleFactor(0.84)
                }
                Spacer(minLength:0)
                Image(systemName:"arrow.up.right").meterLabel()
            }.foregroundStyle(ink).padding(.horizontal,11).frame(height:54).background(islandBase,in:RoundedRectangle(cornerRadius:15))
        }.buttonStyle(IslandRowStyle(radius:15)).preferredColorScheme(.dark)
    }
}
struct UsageQuickSettings:View {
    @ObservedObject var controller:UsageController
    var body:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("本机用量监控")
                Spacer()
                Toggle("本机用量监控",isOn:$controller.settings.enabled).labelsHidden()
            }
            if controller.enabled {
                HStack {
                    Text("收起时显示额度")
                    Spacer()
                    Picker("收起时显示额度",selection:$controller.settings.badge){
                        ForEach(QuotaBadge.allCases,id:\.self){Text($0.rawValue).tag($0)}
                    }.labelsHidden().fixedSize()
                }
            }
            HStack {
                Text(controller.settings.automatic ? "本分区全部项目 · 自动发现新项目":"仅统计手选目录，关闭后停止采集。").hint()
                Spacer()
                Button("打开用量中心 ↗"){controller.show?(nil)}.buttonStyle(.plain).foregroundStyle(mint)
            }
        }
    }
}
final class UsageWindow:NSWindow {
    weak var controller:UsageController?
    init(controller:UsageController) {
        super.init(contentRect:NSRect(x:0,y:0,width:950,height:695),styleMask:[.titled,.closable,.miniaturizable,.resizable,.fullSizeContentView],backing:.buffered,defer:false)
        self.controller=controller
        title="任务岛 · 用量中心";titleVisibility = .hidden;titlebarAppearsTransparent=true
        isReleasedWhenClosed=false
        appearance=NSAppearance(named:.darkAqua)
        backgroundColor=NSColor(calibratedRed:0.07,green:0.075,blue:0.105,alpha:1)
        contentMinSize=NSSize(width:808,height:520)
        let host=NSHostingView(rootView:UsageDashboard(controller:controller))
        host.sizingOptions=[];contentView=host
        center()
        setFrameAutosaveName("UsageCenter49")
    }
    func present(){
        controller?.windowVisible=true
        if isMiniaturized {deminiaturize(nil)}
        NSApp.activate(ignoringOtherApps:true)
        makeKeyAndOrderFront(nil)
        controller?.refresh(force:true)
    }
    override func close(){controller?.windowVisible=false;super.close()}
    override func performKeyEquivalent(with event:NSEvent)->Bool {
        if event.modifierFlags.intersection([.command,.control,.shift,.option]) == .command,
           let key=event.charactersIgnoringModifiers?.lowercased(){
            if key=="w" {performClose(nil);return true}
            if key=="r" {controller?.refresh(force:true);return true}
            if let editor=firstResponder as? NSTextView,editor.isEditable {
                if key=="v" {editor.paste(nil);return true}
                if key=="a" {editor.selectAll(nil);return true}
            }
        }
        return super.performKeyEquivalent(with:event)
    }
}
struct UsageDashboard:View {
    @ObservedObject var controller:UsageController
    private var page:UsagePage {controller.enabled ? controller.page:.settings}
    private var detail:UsageTask? {controller.selected.flatMap{controller.data.tasks[$0]}}
    var body:some View {
        HStack(spacing:0) {
            sidebar
            Divider()
            VStack(alignment:.leading,spacing:0) {
                header
                if !controller.error.isEmpty {
                    Label(controller.error,systemImage:"exclamationmark.triangle").foregroundStyle(amber).padding(.horizontal,23).padding(.bottom,12)
                }
                ScrollView {
                    VStack(alignment:.leading,spacing:14) {
                        if let row=detail {UsageDetail(controller:controller,item:row)}
                        else if page == .settings {UsageSettingsView(controller:controller)}
                        else if page == .alerts {UsageAlertView(controller:controller)}
                        else if !controller.settings.automatic && controller.settings.folders.isEmpty {
                            ContentUnavailableView("还没有选择项目",systemImage:"folder.badge.plus",description:Text("在采集设置中添加当前分区的项目或 Orca 入口。"))
                            Button("选择采集目录"){controller.page = .settings}.buttonStyle(Primary())
                        } else {
                            if page == .overview {UsageOverview(controller:controller)}
                            if page == .tasks {UsageTaskBrowser(controller:controller)}
                            if page == .projects {UsageProjects(controller:controller)}
                            if page == .models {UsageModels(controller:controller)}
                        }
                    }.frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,22).padding(.bottom,22)
                }.id((detail?.id ?? page.rawValue)+(controller.selectedProject ?? ""))
            }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
        }.font(.system(size:12.5)).foregroundStyle(ink).tint(accent)
         .background(Color(red:0.076,green:0.08,blue:0.105)).preferredColorScheme(.dark)
    }
    private var sidebar:some View {
        VStack(alignment:.leading,spacing:5) {
            HStack(spacing:9) {
                Wave(active:false).scaleEffect(0.85)
                Text("用量中心").font(.system(size:16,weight:.semibold))
            }.padding(.leading,10).padding(.bottom,21)
            ForEach(UsagePage.allCases,id:\.self){p in
                if p == .alerts {Divider().padding(.vertical,10)}
                Button {
                    controller.page=p;controller.selected=nil;controller.selectedProject=nil;controller.restoredOnly=false
                } label:{
                    HStack(spacing:10) {
                        Image(systemName:p.icon).frame(width:18)
                        Text(p.rawValue)
                        Spacer(minLength:0)
                        if p == .alerts,!controller.notices.isEmpty {Text("\(controller.notices.count)").meterLabel(amber)}
                    }.font(.system(size:13,weight:page==p ? .semibold:.regular))
                     .foregroundStyle(page==p ? accent:sub)
                     .padding(.horizontal,11).frame(height:36)
                     .background(accent.opacity(page==p ? 0.15:0),in:RoundedRectangle(cornerRadius:9))
                     .contentShape(Rectangle())
                }.buttonStyle(IslandRowStyle(radius:9)).disabled(!controller.enabled && p != .settings)
            }
            Spacer(minLength:6)
            VStack(alignment:.leading,spacing:7) {
                Label(controller.settings.zone.title+"分区",systemImage:"lock.shield").foregroundStyle(sub)
                HStack(spacing:5) {
                    Circle().fill(!controller.enabled ? meterMuted:controller.error.isEmpty ? mint:amber).frame(width:6,height:6)
                    Text(!controller.enabled ? "已关闭":controller.data.pending ? "补齐历史中":controller.error.isEmpty ? (controller.settings.automatic ? "自动 · \(controller.data.projectCount) 个项目":"手动选择"):"等待重试")
                }.meterLabel()
                if controller.lastCheck>0 {Text(UsageText.time(controller.lastCheck)+" 检查").meterLabel()}
            }.padding(.horizontal,10).padding(.bottom,20)
        }.padding(.horizontal,12).padding(.top,46).frame(width:162).background(islandBase.opacity(0.72))
    }
    private var header:some View {
        VStack(spacing:12) {
            HStack(spacing:9) {
                if detail != nil {
                    ToolButton(icon:"chevron.left",help:"返回列表"){controller.selected=nil}
                }
                Text(detail==nil ? page.rawValue:"本轮用量").font(.system(size:21,weight:.semibold))
                Spacer()
                if detail==nil && ![UsagePage.settings,.alerts].contains(page) {
                    Picker("统计时段",selection:$controller.period) {
                        ForEach(UsagePeriod.allCases,id:\.self){Text($0.rawValue).tag($0)}
                    }.pickerStyle(.segmented).controlSize(.small).labelsHidden().frame(maxWidth:365)
                }
                if controller.enabled {
                    ToolButton(icon:"arrow.clockwise",help:"重新检查本地日志 ⌘R"){controller.refresh(force:true)}
                }
            }
            if detail==nil && ![UsagePage.settings,.alerts].contains(page) && controller.period == .custom {
                HStack {
                    Spacer()
                    DatePicker("从",selection:$controller.from,in:...Date(),displayedComponents:.date)
                    DatePicker("至",selection:$controller.to,in:...Date(),displayedComponents:.date)
                }.controlSize(.small)
            }
        }.padding(.horizontal,23).padding(.top,35).padding(.bottom,17)
    }
}
