// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import AppKit

struct UsageSettingsView:View {
    @ObservedObject var controller:UsageController
    @MeterState private var confirm=false
    private var discoveryStatus:String {
        let data=controller.data
        if !controller.enabled {return "开启监控后，自动补齐已有会话"}
        if !controller.error.isEmpty {return "暂时无法读取本机索引"}
        if controller.lastCheck==0 {return "正在检查本机会话…"}
        if data.pending {return "已发现 \(data.projectCount) 个项目 · 已检查 \(data.loadedSessions) / \(data.sessionCount) 个会话"}
        if data.projectCount==0 {return "等待本分区出现可识别的会话"}
        return "发现 \(data.projectCount) 个项目 · \(data.meteredProjects) 个有用量 · \(data.sessionCount) 个会话"
    }
    private func pick(_ alias:String?=nil) {
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true;panel.canChooseFiles=false;panel.allowsMultipleSelection=false
        panel.title=alias.map{"添加「"+$0+"」的其他入口"} ?? "添加本地项目"
        panel.prompt="加入"+controller.settings.zone.title+"分区"
        if panel.runModal() == .OK,let url=panel.url {controller.add(url,as:alias)}
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            VStack(alignment:.leading,spacing:12) {
                HStack {
                    Image(systemName:"waveform.path.ecg").meterIcon(mint)
                    Text("本机用量监控").font(.system(size:14,weight:.semibold))
                    Spacer()
                    Toggle("本机用量监控",isOn:$controller.settings.enabled).labelsHidden()
                }
                HStack {
                    Text("收起时显示额度")
                    Spacer()
                    Picker("额度显示",selection:$controller.settings.badge){
                        ForEach(QuotaBadge.allCases,id:\.self){Text($0.rawValue).tag($0)}
                    }.labelsHidden().frame(width:150)
                }
                Text("只显示 30 分钟内且尚未重置的窗口。选择「仅低余额」时使用提醒页的余额阈值。").hint()
                Divider()
                Text("独立分区").fontWeight(.medium)
                Picker("分区",selection:$controller.settings.zone){
                    ForEach(UsageZone.allCases,id:\.self){Text($0.title).tag($0)}
                }.labelsHidden().pickerStyle(.segmented)
                Text("每次只读取当前分区，各分区独立存储。切换分区会自动补齐对应历史，数据不会合并。").hint()
            }.meterCard()
            VStack(alignment:.leading,spacing:11) {
                HStack {
                    Text("监控范围").font(.system(size:14,weight:.semibold))
                    Spacer()
                    Picker("监控范围",selection:$controller.settings.scope) {
                        ForEach(UsageScope.allCases,id:\.self){Text($0.rawValue).tag($0)}
                    }.labelsHidden().pickerStyle(.segmented).frame(width:204)
                }
                if controller.settings.automatic {
                    HStack(spacing:10) {
                        Image(systemName:"folder.badge.gearshape").meterIcon(mint)
                        VStack(alignment:.leading,spacing:4){
                            Text("自动发现本分区的所有项目").fontWeight(.medium)
                            Text(discoveryStatus).meterLabel()
                        }
                        Spacer()
                        if controller.enabled {
                            Button("查看全部项目 ↗"){controller.showAllProjects()}.buttonStyle(.plain).foregroundStyle(mint)
                        }
                    }.padding(.vertical,3)
                    if controller.data.decoderUnavailable {
                        Text("当前电脑缺少 Zstandard 支持，部分压缩历史暂时无法读取。").foregroundStyle(amber)
                    } else if controller.data.unreadable>0 {
                        Text("有 \(controller.data.unreadable) 个会话暂不可读，用量可能不完整。").foregroundStyle(amber)
                    }
                    Text("新项目首次产生本地会话后会自动加入。按 Codex 和 Orca 的工作目录识别项目，不扫描硬盘。公共根目录及无法明确分区的路径会跳过。").hint()
                } else {
                    HStack {
                        Text("已选目录 · "+controller.settings.zone.title).font(.system(size:14,weight:.semibold))
                        Spacer()
                        Button {pick()} label:{Label("添加项目",systemImage:"plus")}.buttonStyle(Primary())
                    }
                    Text("按会话索引中的工作目录精确匹配，不扫描子目录。可给同一项目添加 Orca 入口或其他工作目录。").hint()
                    if controller.settings.folders.isEmpty {Text("此分区尚未选择目录，当前不采集。").foregroundStyle(amber)}
                    ForEach(controller.settings.folders){folder in
                        Divider()
                        HStack(spacing:9) {
                            Image(systemName:"folder").foregroundStyle(accent)
                            VStack(alignment:.leading,spacing:3) {
                                Text(folder.project).lineLimit(1)
                                Text(folder.path).meterLabel().truncationMode(.middle).help(folder.path)
                            }
                            Spacer()
                            Button("关联入口"){pick(folder.project)}
                            ToolButton(icon:"minus",help:"移除目录并停止展示对应记录"){
                                controller.settings.folders.removeAll{$0.id==folder.id}
                            }
                        }
                    }
                    if !controller.message.isEmpty {Text(controller.message).foregroundStyle(amber)}
                }
            }.meterCard()
            VStack(alignment:.leading,spacing:10) {
                UsageSectionTitle(name:"本地存储与隐私",note:"Codex · Orca")
                Text("会话编号、时间、模型、用量和匿名额度快照只保存在本机。标题仅用于当前界面，不保存对话正文、认证文件或工具输出。关闭监控后保留缓存，移除目录不会删除原始日志。").hint()
                HStack {
                    Button("清空本分区缓存…"){confirm=true}.foregroundStyle(amber)
                    Spacer()
                    Text("不上传 · 不调用模型 · 不发送手机提醒").meterLabel()
                }
            }.meterCard()
        }.toggleStyle(.switch).controlSize(.small)
         .alert("清空当前分区的用量缓存？",isPresented:$confirm){
             Button("取消",role:.cancel){}
             Button("清空并关闭监控",role:.destructive){controller.erase()}
         } message:{Text("不会删除 Codex 原始日志。再次开启会重新补齐仍可读取的记录。")}
    }
}

struct UsageAlertView:View {
    @ObservedObject var controller:UsageController
    private func rule(_ text:String,_ toggle:Binding<Bool>,_ value:Binding<Int>,_ limits:ClosedRange<Int>,_ step:Int,_ unit:String)->some View {
        HStack(spacing:10) {
            Toggle(text,isOn:toggle)
            Spacer()
            Stepper("\(value.wrappedValue) "+unit,value:value,in:limits,step:step).monospacedDigit().fixedSize()
        }.frame(minHeight:28)
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            VStack(alignment:.leading,spacing:10) {
                UsageSectionTitle(name:"提醒规则",note:"仅在本机显示，不终止任务")
                rule("额度剩余不超过",$controller.settings.alerts.low,$controller.settings.alerts.percent,1...99,1,"%")
                Divider()
                rule("单项累计达到",$controller.settings.alerts.task,$controller.settings.alerts.taskWan,1...5000,1,"万 Token")
                rule("持续消耗达到",$controller.settings.alerts.sustained,$controller.settings.alerts.minutes,5...360,5,"分钟")
                rule("来源应用在后台，近 5 分钟达到",$controller.settings.alerts.background,$controller.settings.alerts.backgroundWan,1...1000,1,"万 Token")
                rule("近 1 分钟达到前 5 分钟均速的",$controller.settings.alerts.spike,$controller.settings.alerts.multiplier,2...20,1,"倍")
                Divider()
                Toggle("预计在下次重置前耗尽",isOn:$controller.settings.alerts.forecast)
                Toggle("完成时显示本轮用量摘要",isOn:$controller.settings.alerts.completion)
                Text("提醒优先让位给等待确认和任务完成。持续消耗要求采样间隔不超过 3 分钟，突增提醒要求近一分钟至少 1 万 Token。后台按采样时前台应用判断。").hint()
            }.meterCard()
            VStack(alignment:.leading,spacing:11) {
                UsageSectionTitle(name:"本次运行的提醒",note:"最多保留 60 条")
                if controller.notices.isEmpty {Text("暂时没有新提醒。").foregroundStyle(meterMuted)}
                ForEach(controller.notices){notice in
                    Button {
                        if let id=notice.task,controller.data.tasks[id] != nil {controller.selected=id}
                        else {controller.page = .overview}
                    } label:{
                        HStack {
                            Image(systemName:"bell.fill").foregroundStyle(amber)
                            Text(notice.text)
                            Spacer()
                            Text(UsageText.time(notice.at)).meterLabel()
                        }.frame(height:29).contentShape(Rectangle())
                    }.buttonStyle(IslandRowStyle(radius:7))
                }
            }.meterCard()
        }.toggleStyle(.switch).controlSize(.small)
    }
}
