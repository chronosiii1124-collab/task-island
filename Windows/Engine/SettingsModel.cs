using System;
using System.Collections.Generic;
using System.Linq;

namespace TaskIsland;

internal enum TaskFilter { All, Running, Waiting, Done }
internal enum PhoneRoute { Board, Bark, Ntfy, WxPusher }

// These decisions are shared by the native views and the synthetic regression tests.
internal static class SettingsModel {
    internal static readonly string[] Apps=["Codex","Orca","Antigravity","DeepSeek Harness","Muse"];
    internal static bool Expand(Preferences p,string phase)=>phase!="done"||p.ExpandOnCompletion;
    internal static int Home(Preferences p)=>p.Workspace.Length==0 && p.Apps.Count==0 && p.LocalTasks.Count==0 ? 0 : 1;

    internal static bool Includes(Job job,TaskFilter filter)=>filter switch {
        TaskFilter.Running=>job.Phase=="running",
        TaskFilter.Waiting=>job.Phase=="waiting",
        TaskFilter.Done=>job.Phase=="done",
        _=>true
    };
    internal static Job[] List(IEnumerable<Job> jobs,string keyword,string? app,string? folder)=>
        Lookup.Tasks(jobs,keyword,app,folder).OrderBy(j=>j.Phase switch{
            "waiting"=>0,"running"=>1,"uncertain"=>2,_=>3
        }).ThenByDescending(j=>j.Start).ToArray();
    internal static string Summary(Job[] jobs){
        var run=jobs.Count(j=>Includes(j,TaskFilter.Running));
        var wait=jobs.Count(j=>Includes(j,TaskFilter.Waiting));
        if(wait>0)return $"{run} 项进行中，{wait} 项需要你确认";
        return run>0?$"{run} 项进行中":jobs.Length>0?$"共 {jobs.Length} 项任务，暂无进行中的任务":"暂无任务";
    }

    internal static (string Title,string Hint) PhoneCopy(PhoneRoute route)=>route switch{
        PhoneRoute.Board=>("局域网看板","同一网络下查看任务"),
        PhoneRoute.Bark=>("Bark","iPhone 锁屏通知"),
        PhoneRoute.Ntfy=>("ntfy","Android 和 iPhone"),
        _=>("WxPusher","微信与客户端提醒")
    };
    internal static bool Active(PhoneRoute route,Preferences p,bool boardActive)=>route switch{
        PhoneRoute.Board=>boardActive,
        PhoneRoute.Bark=>p.BarkBinding!=null&&p.BarkConfirmed&&p.BarkEnabled,
        PhoneRoute.Ntfy=>p.NtfyBinding!=null,
        _=>p.WxBinding!=null
    };

    // The seven local dates (not seven fixed 24-hour windows) match the project ranking.
    internal static long[] Week(MeterReport report,DateTime today){
        var result=new long[7];
        var first=today.Date.AddDays(-6);
        void Add(double at,long n){
            if(!double.IsFinite(at)||at<0||at>253402300799)return;
            int i=(DateTimeOffset.FromUnixTimeSeconds((long)at).LocalDateTime.Date-first).Days;
            if(i>=0&&i<7)result[i]+=n;
        }
        if(report.Points.Length==0)foreach(var t in report.Turns)Add(t.Start,t.Count.Total);
        else{
            var keys=report.Turns.Select(t=>(t.Thread,t.Id)).ToHashSet();
            foreach(var p in report.Points)if(keys.Contains((p.Thread,p.Turn)))Add(p.At,p.Count.Total);
        }
        return result;
    }
}
