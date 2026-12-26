using System;
using System.Linq;
using System.Collections.Generic;

namespace TaskIsland;

// Only counters, status constants and error types go into the copyable diagnostics.
public sealed class ScanStats {
    public int Candidates,Matched,Invalid,Outside;
    public double Newest,OutsideAt;
    public void Reject(double at){Outside++;OutsideAt=Math.Max(OutsideAt,at);}
    public void Accept(double at){Matched++;Newest=Math.Max(Newest,at);}
    public string Summary(int recognized)=>recognized>0?$"识别 {recognized} 条":
        Outside>0&&Matched==0?"项目不匹配 · 核对目录或子目录选项":
        Invalid>0?"部分记录不完整或状态未知":Matched>0?"已匹配 · 等待新一轮":"没有近期记录";
}

internal static class SafeReport {
    public static string Error(Exception e) {
        var chain=new List<string>();
        for(Exception? x=e;x!=null && chain.Count<4;x=x.InnerException)
            chain.Add(x.GetType().Name+$" 0x{x.HResult:X8}");
        return string.Join(" → ",chain);
    }
    public static string Phase(string phase)=>phase switch {
        "running"=>"进行中","waiting"=>"待确认","done"=>"已完成","failed"=>"失败","stopped"=>"已停止",_=>"未确认"};
}
internal sealed class SignalHistory(double start) {
    readonly Dictionary<string,(double At,int Count,string Detail)> steps=new();
    readonly HashSet<string> seen=new();
    public void Set(string stage,string detail,double now,bool repeat=false) {
        steps.TryGetValue(stage,out var old);
        if(!repeat && old.Detail==detail)return;
        steps[stage]=(now,old.Count+1,detail);
    }
    public void Observe(IReadOnlyList<Job> matched,IReadOnlyList<Job> live,ScanStats stats,double now) {
        bool fresh=matched.Any(x=>x.Start>=start||x.Updated>=start||x.Phase=="running");
        if(!steps.ContainsKey("事件"))Set("事件","等待新事件",now);
        if(stats.OutsideAt>=start && !fresh)Set("事件","近期记录在范围外",now);
        if(stats.Newest>=start && !fresh && stats.Invalid>0)Set("事件","项目已匹配 · 状态未识别",now);
        foreach(var job in live.Where(j=>j.Start>=start||j.Updated>=start||j.Phase=="running").OrderBy(j=>j.Updated)) {
            if(!seen.Add(job.EventKey))continue;
            Set("事件","已收到",now,true);
            Set("状态",SafeReport.Phase(job.Phase),now,true);
        }
        if(seen.Count>2048)seen.Clear();
        Set("项目",$"候选 {stats.Candidates} · 命中 {stats.Matched} · 范围外 {stats.Outside} · 格式异常 {stats.Invalid}",now);
        if(live.Count==0 && seen.Count==0)Set("状态",matched.Count>0?"旧轮次已过滤":stats.Summary(0),now);
    }
    // Older read receipts also appear in each poll. They must not erase a new card's status.
    double lastNoticeAt=double.NegativeInfinity;
    public void Notice(Job row,string reason,double now){
        if(row.Updated<lastNoticeAt)return;
        lastNoticeAt=row.Updated;
        Set("提醒",reason,now);
    }
    public string Describe()=>string.Join(" · ",new[]{"客户端","来源","事件","项目","状态","提醒","跳转"}.Select(k=>{
        if(!steps.TryGetValue(k,out var e))return k+(k=="跳转"?" 未点击":" 待验证");
        return $"{k} +{Math.Max(0,e.At-start):0}s ×{e.Count} {e.Detail}";
    }));
}

internal sealed record ReadReport(ScanStats Stats,int Windows,string Access,List<Job> Matched,List<Job> Live,string Version);
