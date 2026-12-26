using System;
using System.Linq;
using System.Collections.Generic;
namespace TaskIsland;
static class Analytics {
    public static (double Hours,bool BeforeReset)? Forecast(UsageWindowInfo q,UsageWindowInfo[] history,double now){
        if(!q.Fresh(now)||now-q.At>600||q.Reset is not long reset)return null;
        var points=history.Where(p=>Compatible(q,p)&&p.At<=q.At&&p.At>=now-3600).OrderBy(p=>p.At).ToArray();
        if(points.Select(p=>p.At).Distinct().Count()<3||q.At-points[0].At<600||points.Zip(points.Skip(1)).Any(x=>x.Second.At-x.First.At>1200) || !Stable(points))return null;
        var delta=q.Used-points[0].Used;
        if(delta<=0)return null;
        double hours=(100-q.Used)*(q.At-points[0].At)/delta/3600;
        return (Math.Max(0,hours-Math.Max(0,now-q.At)/3600),q.At+hours*3600<reset);
    }
    static bool Compatible(UsageWindowInfo a,UsageWindowInfo b)=>a.Account==b.Account&&a.Plan==b.Plan&&a.Minutes==b.Minutes&&
        a.Reset is long r&&b.Reset is long other&&Math.Abs(r-other)<=Math.Min(120,a.Minutes*.1)&&Math.Max(a.At,b.At)<Math.Min(r,other);
    static bool Stable(UsageWindowInfo[] points){
        double high=points[0].Used;double? dip=null,second=null;
        foreach(var p in points){
            if(p.Used<high){
                if(high-p.Used>1.000001||p.At-dip>90)return false;
                dip??=p.At;
            }else{
                if(dip is double start){
                    if(p.At-start>1200)return false;
                    if(p.At-start>90||start==p.At)second=p.At;
                    dip=null;
                }else if(p.At>second){
                    if(p.At-second>1200)return false;
                    second=null;
                }
                high=p.Used;
            }
        }
        return dip==null&&second==null;
    }
    public static double Observed(UsageWindowInfo[] points){
        double sum=0;
        foreach(var group in points.Where(p=>p.Reset.HasValue).GroupBy(p=>(p.Account,p.Plan,p.Minutes))){
            var cycle=new List<UsageWindowInfo>();
            void Flush(){if(cycle.Count>1&&Stable(cycle.ToArray()))sum+=Math.Max(0,cycle[^1].Used-cycle[0].Used);cycle.Clear();}
            foreach(var p in group.OrderBy(p=>p.At)){
                if(cycle.Count>0&&!Compatible(cycle[0],p))Flush();
                cycle.Add(p);
            }
            Flush();
        }
        return sum;
    }
    public static MeterReport DropInherited(MeterReport report){
        if(report.Parents.Count==0)return report;
        var turns=report.Turns.DistinctBy(t=>(t.Thread,t.Id)).ToDictionary(t=>(t.Thread,t.Id));
        var points=report.Points.ToLookup(p=>(p.Thread,p.Turn));
        var inherited=new HashSet<(Guid,Guid)>();
        foreach(var t in turns.Values){
            var seen=new HashSet<Guid>{t.Thread};
            var tid=t.Thread;
            while(report.Parents.TryGetValue(tid,out var pid)&&seen.Add(pid)&&seen.Count<=64){
                if(turns.TryGetValue((pid,t.Id),out var parent)&&parent.Start==t.Start&&parent.Project==t.Project&&parent.Account==t.Account&&
                   parent.Count==t.Count&&points[(pid,t.Id)].Select(p=>(p.At,p.Count)).SequenceEqual(points[(t.Thread,t.Id)].Select(p=>(p.At,p.Count)))){
                    if(!inherited.Contains((pid,t.Id)))inherited.Add((t.Thread,t.Id));
                    break;
                }
                tid=pid;
            }
        }
        return inherited.Count==0?report:report with{
            Turns=report.Turns.Where(t=>!inherited.Contains((t.Thread,t.Id))).ToArray(),
            Points=report.Points.Where(p=>!inherited.Contains((p.Thread,p.Turn))).ToArray()};
    }
    public static MeterTurn[] Merge(MeterReport report)=>Families(report).Turns;
    public static MeterReport Families(MeterReport report){
        if(report.Parents.Count==0)return report;
        var map=new Dictionary<(Guid,Guid),(Guid,Guid)>();
        var groups=report.Turns.ToLookup(t=>t.Thread);
        var sums=new Dictionary<(Guid,Guid),MeterTurn>();
        foreach(var turn in report.Turns){
            var root=turn;var visited=new HashSet<Guid>{turn.Thread};
            while(report.Parents.TryGetValue(root.Thread,out var pid)){
                if(!visited.Add(pid)){root=turn;break;}
                var possible=groups[pid].Where(p=>p.Account==root.Account&&p.Project==root.Project&&p.Start<=root.Start &&
                    (root.ParentTurn.HasValue?p.Id==root.ParentTurn:(p.End>=root.Start||p.End==null&&p.Phase=="进行中"))).Take(2).ToArray();
                if(possible.Length!=1||visited.Count>64){root=turn;break;}
                root=possible[0];
            }
            if(turn.RootTurn is Guid expected&&expected!=turn.Id&&expected!=root.Id)root=turn;
            var key=(root.Thread,root.Id);
            map[(turn.Thread,turn.Id)]=key;
            sums[key]=root with {Count=(sums.TryGetValue(key,out var prev)?prev.Count:TokenUsage.Zero)+turn.Count};
        }
        return report with {Turns=sums.Values.OrderByDescending(t=>t.Start).ToArray(),
            Points=report.Points.Select(p=>map.TryGetValue((p.Thread,p.Turn),out var k)?p with{Thread=k.Item1,Turn=k.Item2}:p).ToArray(),Parents=new()};
    }
}
