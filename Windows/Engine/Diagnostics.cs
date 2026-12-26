using System;
using System.Linq;
using System.Collections.Generic;

namespace TaskIsland;

// Observe one real run. No synthetic tasks, prompts, or outbound tests.
public sealed class AppProbe {
    readonly double since;
    public AppProbe(double now) {since=seen=now;}
    string? id;
    string entry="",route="";
    double seen;
    public bool Running {get;private set;}
    public int? Percent {get;private set;}
    public string? Outcome {get;private set;}
    public bool Pending {get;private set;}
    public bool Sampling(double now)=>Outcome==null && now-since<60;
    public void Observe(IEnumerable<Job> jobs,string app,double now) {
        if(Outcome!=null || (id==null && !Sampling(now)))return;
        var rows=jobs.Where(j=>j.App==app);
        var match=id==null ? rows.Where(j=>j.Start>=since || j.Phase=="running" || j.Phase=="waiting" && j.Updated>=since-4)
            .OrderByDescending(j=>j.Start).FirstOrDefault() : rows.FirstOrDefault(j=>j.RunKey==id);
        if(match==null)return;
        id=match.RunKey;seen=now;
        entry=match.Id.StartsWith("skill-")?"Skill":match.Window!=0?"界面":"会话";
        route=match.Turn && (app is "Antigravity" or "DeepSeek Harness" or "Codex" or "Orca") ? "会话定位待验证" : match.Window!=0?"原窗口定位":"仅可切回软件";
        Running|=match.Phase=="running";
        Pending|=match.Phase=="waiting";
        Percent=match.Percent??Percent;
        if(match.Phase is "done" or "failed" or "stopped")Outcome=match.Phase;
    }
    public string Text(double now) {
        if(id==null)return Sampling(now)?$"请在软件里发一句话 · 快速检测还剩 {Math.Ceiling(60-(now-since))} 秒":
            "未检测到新任务 · 核对工作区或校准按钮";
        if(Outcome==null && now-seen>5)return "任务信号中断 · 未确认结束，请检查窗口或工作区";
        var parts=new List<string>{entry};
        if(Running)parts.Add("已识别运行");
        if(Percent!=null)parts.Add(Outcome==null?$"进度 {Percent}%":"可读百分比");
        else if(Running)parts.Add("仅计时");
        if(Pending)parts.Add("曾待确认");
        parts.Add(Outcome switch {"done"=>Running?"已识别结束":"仅捕捉到结束","failed"=>"已识别失败","stopped"=>"已识别停止",_=>"结束待验证"});
        parts.Add(route);
        return string.Join(" · ",parts);
    }
}

public static class DetectionPolicy {
    public static bool PreferSessions(List<Job> sessions,double now) =>
        sessions.Any(j=>j.Phase is "running" or "waiting" || now-j.Updated<5);
    // Window refreshes and background jobs may briefly leave a conversation idle.
    public static Job Stabilize(Job row,HashSet<string> running,double now) =>
        row.App=="Antigravity" && row.Phase=="done" && running.Contains(row.Id) && now-row.Updated<2
        ? row with {Phase="running"} : row;
}
