using System;
using System.Collections.Generic;
using System.Linq;
using System.Diagnostics;
using System.Threading.Tasks;
using System.IO;
using System.Windows.Automation;
using System.Runtime.InteropServices;

namespace TaskIsland;

static class Desktop {
    delegate bool Callback(IntPtr hwnd,IntPtr state);
    [DllImport("user32.dll")] static extern bool EnumWindows(Callback fn,IntPtr state);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w,out int pid);
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    public static string? ForegroundApp(){
        try{
            GetWindowThreadProcessId(GetForegroundWindow(),out var pid);
            using var p=Process.GetProcessById(pid);
            return p.MainModule?.FileName is string path?Supported.Product(path)??"other":null;
        }catch(Exception){return null;}
    }
    public record WindowInfo(long Handle,string File,string Instance);
    public static List<WindowInfo> Windows() {
        var list=new List<WindowInfo>();
        EnumWindows((handle,_)=>{
            if(!IsWindowVisible(handle))return true;
            GetWindowThreadProcessId(handle,out var pid);
            if(pid==Environment.ProcessId)return true;
            try {
                using var p=Process.GetProcessById(pid);
                if(p.MainModule?.FileName is string path)
                    list.Add(new(handle.ToInt64(),path,$"{pid}-{p.StartTime.Ticks}"));
            }catch(Exception) { /* Protected or closed window. */ }
            return true;
        },0);
        return list;
    }
    public static Job? FocusedTask(List<Source> apps,List<WindowInfo> windows,List<Job> rows) {
        try {
            if(apps.Count==0||rows.Count==0)return null;
            var handle=GetForegroundWindow();
            var window=windows.Find(w=>w.Handle==handle.ToInt64());
            if(window==null)return null;
            var app=apps.Find(a=>string.Equals(a.Path,window.File,StringComparison.OrdinalIgnoreCase));
            if(app==null)return null;
            GetWindowThreadProcessId(handle,out var pid);
            var element=AutomationElement.FocusedElement;
            if(element==null||element.Current.ProcessId!=pid)return null;
            var type=element.Current.ControlType;
            if(type!=ControlType.ListItem && type!=ControlType.TreeItem && type!=ControlType.TabItem&&type!=ControlType.DataItem)return null;
            if(!element.TryGetCurrentPattern(SelectionItemPattern.Pattern,out var raw)||raw is not SelectionItemPattern item||!item.Current.IsSelected)return null;
            var id=element.Current.AutomationId;
            var label=element.Current.Name;
            var candidates=rows.Where(j=>j.App==app.Name).ToList();
            var ranks=candidates.Select(j=>JumpPolicy.Rank(j,id,label,false)).ToList();
            int best=JumpPolicy.UniqueBest(ranks);
            if(best<0 || !Jump.NavigationItem(element,window,candidates[best],ranks[best])||GetForegroundWindow()!=handle)return null;
            return candidates[best];
        } catch(Exception) {return null;}
    }
    public static Snapshot Inspect(WindowInfo win,bool muse) {
        var buttons=new List<string>();
        var bars=new List<Bar>();
        bool complete=true;
        try {
            var root=AutomationElement.FromHandle((IntPtr)win.Handle);
            var types=new OrCondition(new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Button),
                new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.ProgressBar));
            // Query indexed properties only for buttons and progress bars, never edit fields.
            var cache=new CacheRequest();
            cache.Add(AutomationElement.ControlTypeProperty);
            cache.Add(AutomationElement.NameProperty);
            cache.Add(AutomationElement.AutomationIdProperty);
            cache.Add(RangeValuePattern.MinimumProperty);
            cache.Add(RangeValuePattern.MaximumProperty);
            cache.Add(RangeValuePattern.ValueProperty);
            cache.Add(ValuePattern.ValueProperty);
            cache.AutomationElementMode=AutomationElementMode.None;
            using(cache.Activate()) {
                var matches=root.FindAll(TreeScope.Descendants,types);
                var ordinals=new Dictionary<string,int>();
                foreach(AutomationElement element in matches) {
                    var attr=element.Cached;
                    if(attr.ControlType==ControlType.Button) {
                        if(attr.Name is {Length:>0} && attr.Name.Length<=(muse?240:60))buttons.Add(attr.Name);
                    } else {
                        int? value=null;
                        object Raw(AutomationProperty id)=>element.GetCachedPropertyValue(id,true);
                        if(Raw(RangeValuePattern.MinimumProperty) is double min && Raw(RangeValuePattern.MaximumProperty) is double max &&
                           Raw(RangeValuePattern.ValueProperty) is double v && max>min && min<=v && v<=max)
                            value=(int)Math.Floor(100*(v-min)/(max-min));
                        else if(Raw(ValuePattern.ValueProperty) is string text && text.Trim().EndsWith('%')&&
                                int.TryParse(text.Trim().TrimEnd('%'),out var pct)&&pct is >=0 and <=100)value=pct;
                        var key=attr.AutomationId??"";
                        var index=ordinals.GetValueOrDefault(key);
                        ordinals[key]=index+1;
                        var label=System.Text.RegularExpressions.Regex.Replace(attr.Name??"",@"\d+([.,]\d+)?\s*[%％]","").Trim();
                        bars.Add(new(key+"/"+index,label,value));
                    }
                }
            }
        } catch(Exception) {complete=false;}
        return new(win.Handle,win.Instance,buttons,bars,complete);
    }
}

sealed class Monitor {
    readonly Dictionary<string,Tracker> trackers=new(StringComparer.OrdinalIgnoreCase);
    readonly HashSet<string> runningTurns=new();
    Task<Job?>? focusWork;
    readonly Dictionary<string,(long Since,Task<List<Snapshot>> Work)> pendingUI=new();
    // A provider that stalls must not block all three session readers indefinitely.
    List<Snapshot> Sample(string name,Desktop.WindowInfo[] wins) {
        if(pendingUI.TryGetValue(name,out var pending)&&pending.Work.IsCompleted){
            pendingUI.Remove(name);
            // Consume a slower response once, only for the same live windows.
            if(pending.Work.IsCompletedSuccessfully&&Environment.TickCount64-pending.Since<3000&&
                pending.Work.Result.Select(s=>(s.Window,s.Process)).SequenceEqual(wins.Select(w=>(w.Handle,w.Instance))))
                return pending.Work.Result;
        }
        if(!pendingUI.ContainsKey(name)){
            var probe=Task.Run(()=>wins.Select(w=>Desktop.Inspect(w,false)).ToList());
            pendingUI[name]=(Environment.TickCount64,probe);
            if(probe.Wait(380)){pendingUI.Remove(name);return probe.Result;}
        }
        return wins.Select(w=>new Snapshot(w.Handle,w.Instance,new(),new(),false)).ToList();
    }
    Job? Focus(List<Source> sources,List<Desktop.WindowInfo> windows,List<Job> rows){
        if(focusWork is {IsCompleted:false}||rows.Count==0)return null;
        focusWork=Task.Run(()=>Desktop.FocusedTask(sources,windows,rows));
        return focusWork.Wait(160)?focusWork.Result:null;
    }
    readonly Dictionary<string,SessionReader.DshEntry> deepCache=new();
    readonly CodexReader codex=new(),orca=new();
    readonly string home=ProfileStore.UserFolder(Environment.SpecialFolder.UserProfile);
    readonly double startup=Clock();
    readonly Dictionary<string,(Source Choice,string Folder,SessionWindow History)> enabled=new();
    public static double Clock()=>DateTimeOffset.UtcNow.ToUnixTimeMilliseconds()/1000d;
    string? lastSelection;
    bool observedFocus;
    internal sealed record Result(List<Job> Jobs,Dictionary<string,string> State,Job? Selected,Dictionary<string,ReadReport> Reports);
    readonly Dictionary<string,(double At,List<Job> Rows)> recent=new();
    readonly Dictionary<string,string> versions=new(StringComparer.OrdinalIgnoreCase);
    string Version(string path){
        if(!versions.TryGetValue(path,out var version)){
            try {
                var v=FileVersionInfo.GetVersionInfo(path);
                version=$"{v.FileMajorPart}.{v.FileMinorPart}.{v.FileBuildPart}";
            }catch(Exception){version="未知";}
            versions[path]=version;
        }
        return version;
    }
    public static Source Resolve(Source source,IEnumerable<Desktop.WindowInfo> windows) {
        if(Path.IsPathFullyQualified(source.Path))return source;
        var paths=windows.Select(w=>w.File).Where(p=>Supported.Product(p)==source.Name)
            .Distinct(StringComparer.OrdinalIgnoreCase).Take(2).ToArray();
        return paths.Length==1?source with{Path=paths[0]}:source;
    }
    internal Result Read(Source[] apps,string folder,double choiceAt) {
        var reports=new Dictionary<string,ReadReport>();
        var now=Clock();
        var state=new Dictionary<string,string>();
        var rows=new List<Job>();
        var allowed=apps.Where(a=>a.Enabled && Supported.Names.Contains(a.Name)).ToArray();
        var windows=allowed.Length>0?Desktop.Windows():new List<Desktop.WindowInfo>();
        foreach(var key in enabled.Keys.Except(allowed.Select(a=>a.Name)).ToArray()){
            enabled.Remove(key);trackers.Remove(key);recent.Remove(key);pendingUI.Remove(key);
            if(key=="Orca")orca.Reset();if(key=="Codex")codex.Reset();
            if(key=="DeepSeek Harness")deepCache.Clear();
        }
        var readable=new List<Source>();
        foreach(var item in allowed) {
            var app=Resolve(item,windows);
            var scope=item.WorkFolder??folder;
            if(!Supported.DirectoryOK(scope)){
                state[item.Path]="目录不可用 · 请重新选择项目";
                reports[item.Name]=new(new(),0,"目录不可用",new(),new(),"未知");
                recent.Remove(item.Name);continue;
            }
            if(!enabled.TryGetValue(item.Name,out var record)||record.Choice!=item||record.Folder!=scope) {
                enabled[item.Name]=(item,scope,new SessionWindow(Math.Max(choiceAt,startup)));
                recent.Remove(item.Name);trackers.Remove(item.Name);pendingUI.Remove(item.Name);
                if(item.Name=="Orca")orca.Reset();if(item.Name=="Codex")codex.Reset();
                if(item.Name=="DeepSeek Harness")deepCache.Clear();
            }
            var history=enabled[item.Name].History;
            readable.Add(app);
            var wins=windows.Where(w=>string.Equals(w.File,app.Path,StringComparison.OrdinalIgnoreCase)).ToArray();
            var sessions=new List<Job>();
            var rawRows=new List<Job>();
            var stats=new ScanStats();
            string access=app.Controls?"仅窗口":"可读取";
            void Report(){
                reports[item.Name]=new(stats,wins.Length,access,rawRows,sessions,wins.Length>0?Version(wins[0].File):"未知");
            }
            if(!app.Controls) {
                try {
                    if(string.IsNullOrEmpty(home))throw new DirectoryNotFoundException();
                    if(app.Name=="Antigravity"&&app.SummaryDatabase!=null&&!Supported.SummaryFile(app.SummaryDatabase))throw new FileNotFoundException();
                    if(app.Name=="Antigravity")access=app.SummaryDatabase==null?"默认摘要库可读":"指定摘要库可读";
                    sessions=app.Name switch {
                        "Antigravity"=>SessionReader.Antigravity(app.SummaryDatabase??Path.Combine(home,".gemini","antigravity","conversation_summaries.db"),scope,now,now-86400,app.IncludeChildren,stats),
                        "Orca"=>orca.Read(home,scope,app.IncludeChildren,now,now-86400,true),
                        "Codex"=>codex.Read(home,scope,app.IncludeChildren,now,now-86400),
                        "DeepSeek Harness"=>SessionReader.Dsh(Path.Combine(home,".dsh","storages","session_projcache","sessions"),scope,now,now-86400,deepCache,app.IncludeChildren,stats),
                        _=>new()
                    };
                    rawRows=sessions;
                    if(item.Name is "Codex" or "Orca"){
                        foreach(var job in sessions)stats.Accept(job.Updated);
                        if((item.Name=="Orca"?orca:codex).Partial)access="部分记录不可读";
                    }
                    sessions=history.Filter(rawRows,now)
                        .Select(s=>DetectionPolicy.Stabilize(s,runningTurns,now)).ToList();
                    rawRows=rawRows.Select(j=>j with{Phase=DetectionPolicy.Stabilize(j,runningTurns,now).Phase}).ToList();
                    recent[item.Name]=(now,sessions);
                    rows.AddRange(sessions);
                    if(DetectionPolicy.PreferSessions(sessions,now)||!app.Fallback) {
                        trackers.Remove(item.Name);pendingUI.Remove(item.Name);
                        state[item.Path]=sessions.Any(j=>j.Phase is "running" or "waiting")?"已识别活动会话":
                            sessions.Count>0?"已识别结束":rawRows.Count>0?"已匹配记录 · 等待新对话":stats.Summary(0);
                        if(access=="部分记录不可读")state[item.Path]+=" · 部分记录不可读";
                        Report();continue;
                    }
                } catch(Exception e) {
                    access=(e is FileNotFoundException or DirectoryNotFoundException?"未找到记录库":e is InvalidDataException?"记录格式不匹配":"读库失败")+" "+SafeReport.Error(e);
                    if(recent.TryGetValue(item.Name,out var last)&&now-last.At<6){
                        sessions=last.Rows;rows.AddRange(sessions);
                        access+=" · 暂留上次状态";
                    }
                    if(!app.Fallback||sessions.Count>0){trackers.Remove(item.Name);state[item.Path]=access+" · 正在重试";Report();continue;}
                }
            }
            var samples=Sample(app.Name,wins);
            if(!trackers.TryGetValue(item.Name,out var t))trackers[item.Name]=t=new Tracker();
            var jobs=t.Update(app,samples,wins.Length>0,now);
            rows.AddRange(jobs);
            sessions=[..sessions,..jobs];access+=" · 窗口采样 "+samples.Count(s=>s.Complete);Report();
            state[item.Path]=(app.Controls?"窗口识别 · ":"窗口补检 · ")+(wins.Length==0?"请打开软件":
                jobs.Any(j=>j.Phase=="running")?"已识别运行状态":samples.Any(s=>!s.Complete)?"窗口暂不可读":
                samples.Any(s=>s.Buttons.Any(b=>Rules.Match(b,app.Ready,Rules.Default.ready)))?"已识别发送按钮":"暂无信号");
        }
        runningTurns.Clear();
        runningTurns.UnionWith(rows.Where(j=>j.Phase is "running" or "waiting").Select(j=>j.Id));
        var selection=Focus(readable,windows,rows);
        Job? target=observedFocus && selection is {Phase:not "running"} && selection.RunKey!=lastSelection?selection:null;
        lastSelection=selection?.RunKey;observedFocus=true;
        return new(rows,state,target,reports);
    }
}
