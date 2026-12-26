using System;
using System.Collections.Generic;
using System.Linq;
namespace TaskIsland;
sealed class UsageAlerts {
    readonly Dictionary<string,double> seen=new();
    public readonly List<string> Log=new();
    public int Version {get;private set;}
    double since=DateTimeOffset.UtcNow.ToUnixTimeSeconds();
    public void Clear(){Log.Clear();seen.Clear();Version++;since=DateTimeOffset.UtcNow.ToUnixTimeSeconds();}
    public string? Check(MeterReport report,Preferences p,double now,string? front){
        if(report.Partial)return null;
        string? first=null;
        void Add(string key,string label,int interval=3024000){
            if(seen.TryGetValue(key,out var at)&&now-at<interval)return;
            seen[key]=now;first??=label;Version++;
            Log.Insert(0,DateTime.Now.ToString("HH:mm:ss")+"   "+label);
            if(Log.Count>60)Log.RemoveAt(60);
        }
        foreach(var q in report.Windows.Where(w=>w.Fresh(now)&&w.At>=since&&w.Reset!=null)){
            var key=q.Account+"/"+q.Plan+"/"+q.Minutes+"/"+q.Reset;
            if(p.UsageThreshold>0&&100-q.Used<=p.UsageThreshold)Add("low"+key,q.Label+"余 "+q.Remaining);
            else if(p.ForecastAlert&&Analytics.Forecast(q,report.History,now)?.BeforeReset==true)Add("forecast"+key,q.Label+"可能提前耗尽",3600);
        }
        if(!p.EndSummary&&p.TaskWan<=0&&p.LongMinutes<=0&&p.BackgroundWan<=0&&p.Spike<2)return first;
        report=Analytics.Families(report);
        var points=report.Points.Where(t=>t.At>=now-60*Math.Max(10,Math.Clamp(p.LongMinutes,0,360)+3)).ToLookup(t=>(t.Thread,t.Turn));
        foreach(var t in report.Turns){
            var samples=points[(t.Thread,t.Id)].OrderBy(x=>x.At).ToArray();
            if(samples.Length==0||samples[^1].At<Math.Max(since,now-180))continue;
            string id=t.Thread+"/"+t.Id;
            if(t.Phase=="已完成"&&t.End>=since&&p.EndSummary)Add("end"+id,$"本轮结束 · {t.Count.Total:N0} Token");
            if(t.Phase!="进行中")continue;
            if(p.TaskWan>0&&t.Count.Total>=10000L*p.TaskWan)Add("task"+id,$"本轮已用 {t.Count.Total:N0} Token");
            if(p.LongMinutes>0&&now-samples[0].At>=60L*p.LongMinutes&&samples.Zip(samples.Skip(1)).All(x=>x.Second.At-x.First.At<=180))
                Add("long"+id,$"持续消耗 {p.LongMinutes} 分钟");
            long Sum(int from,int until)=>samples.Where(x=>now-x.At>=from&&now-x.At<until).Sum(x=>x.Count.Total);
            if(p.BackgroundWan>0&&front!=null&&front!=samples[^1].Provider&&Sum(0,300)>=10000L*p.BackgroundWan)
                Add("back"+id,$"后台 5 分钟 {Sum(0,300):N0} Token",1800);
            var previous=Sum(60,360);
            if(p.Spike>=2&&previous>=5000&&t.Start<now-360&&Sum(0,60)>=10000&&Sum(0,60)>=previous/5d*p.Spike)
                Add("spike"+id,"本轮用量突增",1800);
        }
        return first;
    }
}
