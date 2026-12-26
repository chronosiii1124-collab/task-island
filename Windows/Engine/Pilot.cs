using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Text.Json;

namespace TaskIsland;

public static class Supported {
    public static readonly string[] Names={"Antigravity","Codex","Orca","Muse","DeepSeek Harness"};
    // The UI sorts sources independently of the shared rules file.
    public static bool ValidRules(Rules rules) =>
        rules.apps is { } names && names.Length==Names.Length &&
        new HashSet<string>(names,StringComparer.Ordinal).SetEquals(Names) &&
        new[]{rules.transitionBusy,rules.busy,rules.ready,rules.approval}
            .All(group=>group is { Length:>0 } && !group.Any(string.IsNullOrWhiteSpace));
    public static string? Product(string path)=>Path.GetFileNameWithoutExtension(path).ToLowerInvariant() switch {
        "antigravity" or "antigravity ide" or "antigravity-ide"=>"Antigravity","muse"=>"Muse","orca"=>"Orca","codex"=>"Codex","dsh" or "deepseek harness" or "deepseekharness" or "deepseek-harness"=>"DeepSeek Harness",_=>null};
    public static bool SummaryFile(string path) {
        try {
            if(Projects.Normalize(path)==null||!string.Equals(Path.GetFileName(path),"conversation_summaries.db",StringComparison.OrdinalIgnoreCase)
                ||!File.Exists(path)||File.GetAttributes(path).HasFlag(FileAttributes.ReparsePoint))return false;
            for(var dir=new FileInfo(path).Directory;dir!=null;dir=dir.Parent)
                if(dir.Attributes.HasFlag(FileAttributes.ReparsePoint))return false;
            return true;
        }catch(Exception){return false;}
    }
    public static bool DirectoryOK(string? path) {
        try {
            if(Projects.Normalize(path)==null||!Path.IsPathFullyQualified(path!)||path!.StartsWith(@"\\")||!Directory.Exists(path))return false;
            var full=Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
            var home=Path.TrimEndingDirectorySeparator(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile));
            if(full.Equals(home,StringComparison.OrdinalIgnoreCase)||Path.GetPathRoot(full)==full)return false;
            for(DirectoryInfo? dir=new(full);dir!=null;dir=dir.Parent)
                if(dir.Attributes.HasFlag(FileAttributes.ReparsePoint))return false;
            return true;
        } catch {return false;}
    }
}

internal static class IslandPlacement {
    public static (double X,double Y) Dock(double x,double y,double w,double h,double iw,double ih,bool bottom) {
        double dx=Math.Max(0,w-iw),dy=Math.Max(0,h-ih);
        return (x+(bottom?Math.Max(0,dx-12):dx/2),y+(bottom?Math.Max(0,dy-12):Math.Min(12,dy)));
    }
    public static (double X,double Y) InWorkArea(double x,double y,double width,double height,
        double islandWidth,double islandHeight,double? savedX,double? savedY) {
        // WPF work area and window bounds use the same device-independent units.
        double dx=Math.Max(0,width-islandWidth),dy=Math.Max(0,height-islandHeight);
        if(savedX is double left && savedY is double top && left>=x && left<=x+dx && top>=y && top<=y+dy)
            return (left,top);
        return (x+dx/2,y+Math.Min(64,dy));
    }
}

public sealed class Preferences {
    public Guid? NtfyBinding {get;set;}
    public Guid? WxBinding {get;set;}
    public int TaskWan {get;set;}
    public int LongMinutes {get;set;}
    public int BackgroundWan {get;set;}
    public int Spike {get;set;}
    public bool EndSummary {get;set;}
    public bool ForecastAlert {get;set;}
    public int BadgeMode {get;set;}
    public bool SetupPending {get;set;}
    public bool UsageEnabled {get;set;}=true;
    public bool UsageAllProjects {get;set;}=true;
    public UsagePartition UsageArea {get;set;}=UsagePartition.General;
    public string[] UsageExtra {get;set;}=[];
    public string[] UsageAliases {get;set;}=[];
    public string UsageFolder {get;set;}="";
    public bool UsageBadge {get;set;}
    public int UsageThreshold {get;set;}=15;

    public List<Source> Apps {get;set;}=new();
    public List<string> RecentProjects {get;set;}=new();
    public string Workspace {get;set;}="";
    public Guid? BarkBinding {get;set;}
    public bool BarkConfirmed {get;set;}
    public bool BarkEnabled {get;set;}
    public bool Sound {get;set;}=true;
    public bool ExpandOnCompletion {get;set;}=true;
    public bool ShowIsland {get;set;}=true;
    public int Transparency {get;set;}=40;
    public double? Left {get;set;}
    public double? Top {get;set;}
    public Dictionary<string,double> Viewed {get;set;}=new();
    public List<Job> LocalTasks {get;set;}=new();
    public bool Opened(Job row)=>row.ReadAtSource||Viewed.ContainsKey(row.OpenedKey);
    public bool Visible(Job row)=>row.Phase=="running" || !Opened(row);
    // Opening an in-progress conversation is not an acknowledgement of a future result.
    public bool MarkViewed(Job row,double now)=>
        !(row.Turn && row.Phase=="running") && Viewed.TryAdd(row.OpenedKey,now);
    public bool FirstNotice(Job row,double now)=>!Opened(row) && Viewed.TryAdd(row.ReceiptKey,now);
    public int ClearFinished(string app,IEnumerable<Job> rows,double now) {
        int count=0;
        foreach(var row in rows.Where(j=>j.App==app&&j.Result))
            if(MarkViewed(row,now))count++;
        return count;
    }
    public void ChangeWorkspace(string path) {
        if(!Supported.DirectoryOK(path))throw new ArgumentException("请选择一个项目文件夹");
        var next=Path.TrimEndingDirectorySeparator(Path.GetFullPath(path));
        if(Projects.Matches(next,Workspace,false))return;
        RecentProjects=new[]{next,Workspace}.Concat(RecentProjects).Where(x=>!string.IsNullOrEmpty(x))
            .Distinct(StringComparer.OrdinalIgnoreCase).Take(8).ToList();
        Workspace=next;
        Apps=Apps.Select(a=>a with{Enabled=false,WorkFolder=null,IncludeChildren=false}).ToList();
    }
    public void Demo(double now) {
        if(LocalTasks.Any(x=>x.Id.StartsWith("demo-") && x.Phase=="running" && now-x.Start<30))return;
        LocalTasks.RemoveAll(x=>x.Id.StartsWith("demo-"));
        LocalTasks.Add(new("demo-"+Guid.NewGuid().ToString("N"),"体验","30 秒体验任务","running",now,now,0));
    }
    public void Manual(string name,double now) {
        var title=Job.Safe(name,"");
        if(title.Length==0)throw new ArgumentException("请输入不含链接或密钥的简短名称");
        LocalTasks.Add(new("manual-"+Guid.NewGuid().ToString("N"),"手动",title,"running",now,now));
    }
    public bool AdvanceDemo(double now) {
        int i=LocalTasks.FindIndex(x=>x.Id.StartsWith("demo-")&&x.Phase=="running");
        if(i<0)return false;
        var row=LocalTasks[i];double t=Math.Max(0,now-row.Start);
        LocalTasks[i]=row with{Percent=(int)Math.Min(100,t/30*100),Updated=row.Start+Math.Min(t,30),Phase=t>=30?"done":"running"};
        return t>=30;
    }
    public static Preferences Load(string path) {
        if(!File.Exists(path))return new();
        var config=JsonSerializer.Deserialize<Preferences>(File.ReadAllText(path))??throw new InvalidDataException();
        if(config.Apps==null||config.LocalTasks==null||config.Viewed==null)throw new InvalidDataException();
        if(config.Apps.Any(a=>a==null||string.IsNullOrWhiteSpace(a.Path))||
            config.LocalTasks.Any(j=>j==null||string.IsNullOrEmpty(j.Id)||string.IsNullOrEmpty(j.Title)||
                !double.IsFinite(j.Start)||j.Start<0||j.Start>253402300799))throw new InvalidDataException();
        config.RecentProjects=(config.RecentProjects??new()).Where(x=>Projects.Normalize(x)!=null).Take(8).ToList();
        config.Apps=config.Apps.Where(a=>Supported.Names.Contains(a.Name)&&Supported.Product(a.Path)==a.Name).DistinctBy(a=>a.Name).ToList();
        if(!Supported.DirectoryOK(config.Workspace)) {
            config.Workspace="";
            config.Apps=config.Apps.Select(a=>a with{Enabled=false}).ToList();
        }
        config.LocalTasks.RemoveAll(j=>!j.Local||j.App is not ("体验" or "手动"));
        if(!Enum.IsDefined(config.UsageArea))config.UsageEnabled=false;
        if(config.UsageThreshold<0||config.UsageThreshold>100)config.UsageThreshold=15;
        if(config.Transparency is not (25 or 40 or 55))config.Transparency=40;
        return config;
    }
    public void Save(string path)=>ProfileStore.Write(path,this);
}

public sealed class Notices(double startup) {
    readonly Dictionary<string,(string Key,double At)> prior=new();
    public bool Changed(Job row) {
        bool had=prior.TryGetValue(row.RunKey,out var previous);
        prior[row.RunKey]=(row.EventKey,row.Updated);
        if(prior.Count>2048)foreach(var key in prior.Where(x=>x.Value.At<startup-86400).Select(x=>x.Key).ToArray())prior.Remove(key);
        if(!row.Result && row.Phase!="waiting" || previous.Key==row.EventKey)return false;
        return had || (row.Phase=="waiting"?row.Updated:row.Start)>=startup;
    }
}

// A queue stores identities only. Re-resolve them before display so a stale prompt cannot reappear.
public sealed class IslandQueue {
    readonly Queue<string> pending=new();
    public Job? Current {get;private set;}
    double until;
    public void Enqueue(Job row) {
        if(Current?.EventKey!=row.EventKey&&!pending.Contains(row.EventKey))pending.Enqueue(row.EventKey);
    }
    public bool Pending(Job job)=>pending.Contains(job.EventKey);
    public void Dismiss()=>Current=null;
    public bool Advance(IReadOnlyList<Job> live,double seconds) {
        if(Current is Job current) {
            Current=seconds>=until?null:live.FirstOrDefault(x=>x.EventKey==current.EventKey);
            if(Current!=null)return false;
        }
        while(pending.TryDequeue(out var next)) {
            Current=live.FirstOrDefault(j=>j.EventKey==next);
            if(Current==null)continue;
            until=seconds+(Current.Phase=="waiting"?6:7);
            return true;
        }
        return false;
    }
}

public sealed class Activity(double startup) {
    readonly Notices notices=new(startup);
    double lastClean;
    public List<Job> Visible {get;private set;}=new();
    public readonly IslandQueue Queue=new();
    public bool Dirty {get;private set;}
    public List<Job> Update(Preferences prefs,IEnumerable<Job> input,double now,Job? selected=null,Action<Job,string>? trace=null) {
        var events=new List<Job>();
        var rows=input.DistinctBy(j=>j.RunKey).GroupBy(j=>j.ConversationId==null?j.RunKey:j.App+"/"+j.Project+"/"+j.ConversationId)
            .Select(group=>group.MaxBy(j=>j.Start)!).OrderBy(j=>j.Phase switch {"waiting"=>0,"running"=>1,_=>2})
            .ThenByDescending(j=>j.Updated).ToList();
        Dirty=false;
        if(now-lastClean>3600){
            lastClean=now;
            foreach(var key in prefs.Viewed.Where(x=>x.Value<now-86400).Select(x=>x.Key).ToArray()){
                prefs.Viewed.Remove(key);Dirty=true;
            }
        }
        foreach(var j in rows) {
            bool focused=selected?.EventKey==j.EventKey;
            if(j.ReadAtSource || focused)Dirty|=prefs.MarkViewed(j,now);
            bool notify=notices.Changed(j);
            if(!prefs.Visible(j)){
                if(notify||focused)trace?.Invoke(j,j.ReadAtSource?"来源已读":focused?"原会话已选中":"已处理");
                continue;
            }
            bool recover=j.Phase=="waiting"&&now-j.Updated is >=0 and <=600;
            if((notify||recover)&&prefs.FirstNotice(j,now)) {
                Dirty=true;
                Queue.Enqueue(j);trace?.Invoke(j,"已排队");
                if(notify&&!j.Local)events.Add(j);
            } else if(notify&&Queue.Current?.EventKey!=j.EventKey&&!Queue.Pending(j))trace?.Invoke(j,"同一轮已提醒");
        }
        Visible=rows.Where(prefs.Visible).ToList();
        return events;
    }
}

// Scope history to the current opt-in period. A file timestamp changing is not a new run.
public sealed class SessionWindow(double enabledAt) {
    readonly Dictionary<string,Job> seen=new();
    public List<Job> Filter(List<Job> rows,double now){
        var live=new List<Job>();
        foreach(var raw in rows) {
            seen.TryGetValue(raw.RunKey,out var prior);
            var item=raw;
            if(raw.Phase=="waiting") {
                if(prior==null && now-raw.Updated>600)continue;
                // Antigravity changes its modification time without issuing a new question.
                if(raw.App=="Antigravity" && prior?.Phase=="waiting")item=raw with{Updated=prior.Updated};
            } else if(raw.Result && prior==null && raw.Start<enabledAt)continue;
            seen[raw.RunKey]=item;
            live.Add(item);
        }
        foreach(var key in seen.Where(x=>x.Value.Updated<now-86400).Select(x=>x.Key).ToArray())seen.Remove(key);
        return live;
    }
}
