// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI

struct UsageAuditCard:View {
    @ObservedObject var controller:UsageController
    private var data:UsageSnapshot {controller.data}
    private var audit:UsageAudit {data.audit}
    private var checking:Bool {controller.refreshing || data.pending}
    private var problem:Bool {
        data.unreadable>0 || data.errors>0 || !data.unassigned.isEmpty || data.missingAgents>0 ||
        audit.historyIssues>0 || audit.ledgerDifferences>0 || !controller.error.isEmpty
    }
    private var status:String {
        if checking {return "正在核对"}
        if problem {return "有待核对记录"}
        if audit.indexed==0 {return data.sessionCount==0 ? "等待会话":"缺少索引参考值"}
        if audit.indexDifferences>0 {return "索引待同步"}
        if audit.verified<data.sessionCount {return "部分会话已核对"}
        return "本地计数一致"
    }
    private var color:Color {checking || data.sessionCount==0 ? meterMuted:problem || audit.needsReview || audit.indexed<data.sessionCount ? amber:mint}
    private func row(_ title:String,_ number:String,_ tone:Color=sub)->some View {
        HStack {
            Text(title).foregroundStyle(sub)
            Spacer()
            Text(number).monospacedDigit().foregroundStyle(tone)
        }.font(.system(size:12))
    }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Button {controller.auditExpanded.toggle()} label:{
                HStack(spacing:10) {
                    Image(systemName:checking ? "arrow.triangle.2.circlepath":problem ? "exclamationmark.triangle":"checkmark.shield").meterIcon(color)
                    Text("自动对账").font(.system(size:13,weight:.semibold))
                    Text(status).meterLabel(color)
                    Spacer(minLength:6)
                    Text("已核对 \(audit.verified) / \(data.sessionCount) 个会话").meterLabel()
                    if audit.recoveredTurns>0 {Text("补回 \(audit.recoveredTurns) 轮").meterLabel(accent)}
                    Image(systemName:controller.auditExpanded ? "chevron.up":"chevron.down").meterLabel()
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            if controller.auditExpanded {
                Divider()
                row("当前分区 · 全部时间","\(data.projectCount) 个项目   ·   \(data.sessionCount) 个索引会话   ·   \(data.archives) 份压缩日志")
                row("索引与末次累计量","\(audit.verified) 个一致   ·   \(audit.indexDifferences) 个待同步   ·   \(data.unreadable) 个不可读")
                row("增量与累计量","\(audit.ledgerDifferences) 个会话有差异   ·   \(audit.historyIssues) 个历史来源待核对",audit.ledgerDifferences+audit.historyIssues>0 ? amber:sub)
                if audit.unknownBase>0 {row("暂未能核实的期初计数","\(audit.unknownBase.formatted()) Token",amber)}
                if audit.recoveredTurns>0 {
                    Divider()
                    row("已补入项目总量 · \(audit.recoveredTurns) 轮","\(audit.recoveredTokens.formatted()) Token",mint)
                    if audit.prefixes>0 {row("　连续历史 · \(audit.prefixes) 段","\(audit.prefixTokens.formatted()) Token")}
                    if audit.branches>0 {row("　独立旧分支 · \(audit.branches) 份","\(audit.branchTokens.formatted()) Token")}
                    if audit.parents>0 {row("　找回的主会话 · \(audit.parents) 个","\(audit.parentTokens.formatted()) Token")}
                    Text("仅统计通过项目与账号核验的本地记录。独立分支的累计量与新会话分开计算。").hint()
                }
                Divider()
                row("代理归属","\(audit.linked) 轮已关联   ·   \(data.missingAgents) 轮未关联   ·   \(audit.skippedCopies) 条复本已排除")
                if data.missingAgents>0 {Text("未关联代理的 \(audit.unresolvedTokens.formatted()) Token 已计入项目，未分配给主任务。").hint()}
                if audit.inherited>0 {row("不重复计算的继承用量","\(audit.inherited.formatted()) Token")}
                row("任务边界","\(audit.isolatedEnds) 条孤立结束信号   ·   \(data.errors) 个异常   ·   \(data.compactions) 次压缩")
                if !data.unassigned.isEmpty {row("待归属用量","\(data.unassigned.reduce(0){$0+$1.count.total}.formatted()) Token",amber)}
                Text("核对当前分区的本地日志、会话索引和已保存的增量。订阅余额来自账号快照，不能作为逐轮扣费凭证。").hint()
                HStack {
                    Button("重新核对"){controller.refresh(force:true)}.disabled(checking)
                    Spacer()
                    if audit.recoveredTurns>0 {
                        Button("查看补回的任务 ↗"){controller.showRecovered()}.buttonStyle(.plain).foregroundStyle(mint)
                    }
                }
            }
        }.meterCard(13)
    }
}
