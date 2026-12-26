using System;
using System.IO;
using System.Reflection;
using System.Collections.Generic;
using System.Linq;
using System.Text.Json;
using System.Text.RegularExpressions;


namespace TaskIsland;

public sealed record Rules(string[] transitionBusy,string[] busy,string[] ready,string[] approval,string[] apps)
{
    public static readonly Rules Default=JsonSerializer.Deserialize<Rules>(
        Assembly.GetExecutingAssembly().GetManifestResourceStream("detection.json")!)!;
    static string Canonical(string label) => Regex.Replace(label.Trim().ToLowerInvariant(),
        @"\s*[(（](?:esc|escape|enter|return|⌘↵)[)）]$","");
    public static bool Match(string text,string custom,string[] standard) {
        var key=Canonical(text);
        return key.Length is >0 and <=60 && (key==Canonical(custom)||standard.Contains(key));
    }
}
public sealed record Source(string Path,string Name,string Busy="",string Ready="",bool Enabled=true,bool Controls=false,bool Fallback=false,string? WorkFolder=null,bool IncludeChildren=false,string? SummaryDatabase=null);
public sealed record Job(string Id,string App,string Title,string Phase,double Start,double Updated,int? Percent=null,
                         long Window=0,bool Turn=false,string? ConversationId=null,bool ReadAtSource=false,string? Model=null)
{
    [System.Text.Json.Serialization.JsonIgnore] public string? Project {get;init;}
    [System.Text.Json.Serialization.JsonIgnore] public Guid? OrcaSession {get;init;}
    public string Label=>Phase switch {
        "done"=>Turn?"本轮结束":"已完成","failed"=>"失败","stopped"=>"已停止","waiting"=>App=="Codex"?"等你选择":"等你确认","uncertain"=>"未确认",
        "running"=>Percent is int n ? $"{n}%" : "进行中",_=>"状态未知"};
    public bool Result=>Phase is "done" or "stopped" or "failed";
    public bool Local=>Id.StartsWith("demo-")||Id.StartsWith("manual-");
    public string ShortName=>App switch {"Antigravity"=>"反重力","DeepSeek Harness"=>"DSH",_=>App};
    public string OpenedKey=>Phase=="waiting"?"input/"+RunKey+"/"+BitConverter.DoubleToInt64Bits(Updated).ToString("X"):"opened/"+RunKey;
    public string ReceiptKey=>"announced/"+(Phase=="waiting"?OpenedKey:RunKey);
    public string EventKey=>Phase+"/"+OpenedKey;
    public string Clock(double now) {
        var seconds=(long)Math.Clamp((Phase=="running"?now:Updated)-Start,0,8640000);
        return (seconds>=3600?$"{seconds/3600}:":"")+$"{seconds/60%60:00}:{seconds%60:00}";
    }
    public string Code=>Id.Length>=4?Id[^4..].ToUpperInvariant():Id;
    public string RunKey=>Id+"/"+BitConverter.DoubleToInt64Bits(Start).ToString("X");
    public string StartedAt=>DateTimeOffset.FromUnixTimeSeconds((long)Start).ToLocalTime().ToString("HH:mm:ss");
    public string DisplayName=>App=="Muse" && (Title.StartsWith("#")||Title=="Muse 对话"||Title.StartsWith("AI 对话 ")) ? "对话 · "+StartedAt : Title;
    public static string Safe(string? raw,string fallback) {
        if(string.IsNullOrWhiteSpace(raw)||Regex.IsMatch(raw,@"(?i)token|cookie|password|secret|密码|密钥|验证码|令牌|https?://|[a-z0-9_-]{16,}"))return fallback;
        var s=raw.Split('\r','\n')[0].Trim();
        return s.Length==0 ? fallback : string.Concat(s.EnumerateRunes().Take(40));
    }
}
public record Bar(string Key,string Name,int? Value);
public record Snapshot(long Window,string Process,List<string> Buttons,List<Bar> Bars,bool Complete=true);
public static class MuseLabels {
    public static bool IsMuse(Source app)=>string.Equals(Path.GetFileNameWithoutExtension(app.Path),"Muse",StringComparison.OrdinalIgnoreCase);
    static readonly Dictionary<string,string> states=new(StringComparer.OrdinalIgnoreCase) {
        ["working"]="running",["in progress"]="running",["running"]="running",["queued"]="running",["正在工作"]="running",
        ["进行中"]="running",["正在运行"]="running",["已排队"]="running",["needs approval"]="waiting",["waiting for approval"]="waiting",
        ["waiting for you"]="waiting",["等你处理"]="waiting",["等你完成"]="waiting",["正在等待批准"]="waiting",["需要批准"]="waiting",
        ["completed"]="done",["已完成"]="done",["failed"]="failed",["失败"]="failed",["stopped"]="stopped",["已停止"]="stopped"
    };
    public static (bool Input,bool Busy,string? Name) Composer(IEnumerable<string> buttons) {
        foreach(var raw in buttons) {
            var lines=raw.Split('\n',StringSplitOptions.TrimEntries);
            var match=Regex.Match(lines[0],@"^(?:Message in (.+)|消息(?: (.+))?|Message|发消息给\s*(.+)) (?:附加文件|attach files?)\b",RegexOptions.IgnoreCase);
            if(!match.Success)continue;
            var name=match.Groups.Cast<Group>().Skip(1).FirstOrDefault(g=>g.Success)?.Value.Trim();
            var busy=lines.Skip(1).Any(x=>x.ToLowerInvariant() is "停止" or "stop" or "停止生成" or "stop generating");
            return (true,busy,name==null?"主聊天":name.StartsWith("#")?null:Job.Safe(name,""));
        }
        return (false,false,null);
    }
    public static Dictionary<string,string> Rows(IEnumerable<string> labels) {
        var result=new Dictionary<string,string>();
        foreach(var raw in labels) {
            if(raw.Length>240 || raw.Contains('\n'))continue;
            var text=raw.Trim();
            string? title=null,phase=null;
            foreach(var prefix in new[]{"停止任务：","停止任务:","stop task:"}) {
                if(!text.StartsWith(prefix,StringComparison.OrdinalIgnoreCase))continue;
                title=text[prefix.Length..].Trim();phase="running";break;
            }
            if(title==null) {
                text=text.TrimEnd('。','.',' ');
                foreach(var sep in new[]{"。",". "," · "}) {
                    int pos=text.LastIndexOf(sep,StringComparison.Ordinal);
                    if(pos<1||!states.TryGetValue(text[(pos+sep.Length)..],out phase))continue;
                    title=text[..pos].Trim();break;
                }
            }
            if(string.IsNullOrWhiteSpace(title)||phase==null)continue;
            if(result.TryGetValue(title,out var old) && (old=="waiting"||old=="running"&&phase!="waiting"))continue;
            result[title]=phase;
        }
        return result;
    }
}
public class Tracker {
    private sealed class Entry(Job job) {
        public Job Row=job;
        public int Missing,Ready;
    }
    readonly Dictionary<string,Entry> entries=new();
    readonly List<Job> results=new();
    readonly Dictionary<string,double> lastReady=new();
    int sequence;
    public List<Job> Update(Source app,List<Snapshot> samples,bool online,double time) {
        var alive=new HashSet<string>();
        var ready=new HashSet<string>();
        void Report(string key,Snapshot window,string name,int? value,bool turn) {
            alive.Add(key);
            if(!entries.TryGetValue(key,out var e) || (e.Row.Percent==100 && value<100)) {
                if(e!=null)results.Add(e.Row);
                var id="ui-"+Guid.NewGuid().ToString("N");
                string title=Job.Safe(name,(turn?"AI 对话 ":"进度任务 ")+(++sequence));
                e=entries[key]=new Entry(new Job(id,app.Name,title,"running",time,time,value,window.Window,turn));
            }
            e.Missing=e.Ready=0;
            if(e.Row.Phase=="running" || turn && e.Row.Phase=="waiting")
                e.Row=e.Row with{Updated=time,Percent=value,Phase=(!turn && value==100)?"uncertain":"running"};
        }
        foreach(var key in lastReady.Where(p=>time-p.Value>12).Select(p=>p.Key).ToArray())lastReady.Remove(key);
        foreach(var window in samples) {
            var prefix=window.Process+"/"+window.Window+"/";
            bool busy=window.Buttons.Any(b=>Rules.Match(b,app.Busy,Rules.Default.busy));
            var muse=MuseLabels.IsMuse(app);
            var chat=muse?MuseLabels.Composer(window.Buttons):default;
            if(muse) {
                busy|=chat.Busy||window.Buttons.Any(b=>b.Trim().ToLowerInvariant() is "assistant 正在输入" or "assistant is typing" or "助手正在输入");
                if(!string.IsNullOrEmpty(chat.Name) && entries.TryGetValue(prefix+"turn",out var current))
                    current.Row=current.Row with{Title=chat.Name};
                var active=false;
                foreach(var (title,phase) in MuseLabels.Rows(window.Buttons)) {
                    var key=prefix+"muse/"+title;
                    if(phase is "done" or "failed" or "stopped") {
                        if(entries.Remove(key,out var ended))results.Add(ended.Row with{Phase=phase,Updated=time});
                        continue;
                    }
                    active=true;
                    Report(key,window,title,null,true);
                    if(phase=="waiting")entries[key].Row=entries[key].Row with{Phase=phase};
                }
                if(active)continue;
                busy|=window.Buttons.Any(b=>b.Trim().ToLowerInvariant() is "停止任务" or "stop task" or "正在工作" or "working" or "等待智能体" or "waiting for agents"
                    || b.EndsWith("正在工作") || b.EndsWith(" is working",StringComparison.OrdinalIgnoreCase));
            }
            bool needs=muse&&window.Buttons.Any(b=>b.Trim().ToLowerInvariant() is "needs approval" or "waiting for approval" or "需要批准" or "正在等待批准" or "等你处理" or "waiting for you");
            if(needs||window.Buttons.Any(b=>Rules.Match(b,"",Rules.Default.approval))) {
                if(needs && !entries.ContainsKey(prefix+"turn"))Report(prefix+"turn",window,"Muse 对话",null,true);
                if(entries.TryGetValue(prefix+"turn",out var pending)){
                    alive.Add(prefix+"turn");pending.Missing=pending.Ready=0;
                    if(pending.Row.Phase=="running")pending.Row=pending.Row with{Phase="waiting",Updated=time};
                }
                continue;
            }
            var send=window.Buttons.Any(b=>Rules.Match(b,app.Ready,Rules.Default.ready));
            if(muse)send|=(chat.Input&&!busy)||window.Buttons.Any(b=>b.StartsWith("发消息给")||b.StartsWith("send message to ",StringComparison.OrdinalIgnoreCase));
            var weak=window.Buttons.Any(b=>Rules.Match(b,"",Rules.Default.transitionBusy))&&window.Bars.Count==0;
            if(weak&&send)lastReady.Remove(prefix);
            if(weak&&!send&&window.Complete&&(lastReady.ContainsKey(prefix)||entries.ContainsKey(prefix+"turn"))) {
                busy=true;lastReady.Remove(prefix);
            }
            if(busy) {
                var bar=window.Bars.Count==1?window.Bars[0]:null;
                Report(prefix+"turn",window,chat.Name??bar?.Name??"",bar?.Value,true);
                if(bar!=null)continue;
            } else if(send&&!weak) {
                ready.Add(prefix+"turn");
                if(window.Complete)lastReady[prefix]=time;
            }
            foreach(var bar in window.Bars)Report(prefix+"bar/"+bar.Key,window,bar.Name,bar.Value,false);
        }
        foreach(var (key,e) in entries.ToArray()) {
            if(alive.Contains(key))continue;
            if(online && samples.Any(s=>!s.Complete)){e.Missing=e.Ready=0;continue;}
            if(ready.Contains(key)&&e.Row.Phase=="running") {
                e.Missing=0;
                if(++e.Ready<2)continue;
                results.Add(e.Row with{Phase="done",Updated=time});
            } else {
                e.Ready=0;
                if(online && ++e.Missing<3)continue;
                results.Add(e.Row with{Phase="uncertain",Updated=time});
            }
            entries.Remove(key);
        }
        results.RemoveAll(j=>j.Updated<time-86400);
        return entries.Values.Select(e=>e.Row).Concat(results).ToList();
    }
}
