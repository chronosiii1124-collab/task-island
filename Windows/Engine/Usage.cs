// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
using System;
using System.Linq;
using System.Text.Json;
using System.IO;
using System.Buffers;
using System.Collections.Generic;
using System.Text.RegularExpressions;

namespace TaskIsland;

public enum UsagePartition { General, GroupA, GroupB }

public readonly record struct TokenUsage(long Input,long? Cache,long Output,long? Reasoning) {
    public long Total=>Input+Output;
    public static TokenUsage Zero=>new(0,0,0,0);
    public static TokenUsage operator +(TokenUsage a,TokenUsage b)=>new(a.Input+b.Input,a.Cache+b.Cache,a.Output+b.Output,a.Reasoning+b.Reasoning);
    public TokenUsage? Delta(TokenUsage before) {
        if(Input<before.Input || Output<before.Output)return null;
        var c=Cache-before.Cache;var r=Reasoning-before.Reasoning;
        return new(Input-before.Input,c>=0&&c<=Input-before.Input?c:null,Output-before.Output,r>=0&&r<=Output-before.Output?r:null);
    }
    public static TokenUsage? Parse(JsonElement obj){
        long? Value(string key)=>obj.ValueKind==JsonValueKind.Object && obj.TryGetProperty(key,out var v) && v.ValueKind==JsonValueKind.Number &&
            v.TryGetInt64(out var n) && n>=0 && n<=10000000000000L ? n:null;
        var i=Value("input_tokens");var o=Value("output_tokens");var t=Value("total_tokens");
        var c=Value("cached_input_tokens");var r=Value("reasoning_output_tokens");
        if(i==null || o==null || t!=i+o || c>i || r>o)return null;
        return new(i.Value,c,o.Value,r);
    }
}
public sealed record UsageWindowInfo(int Minutes,double Used,long? Reset,double At,string Plan,string Account="") {
    public bool Fresh(double now)=>now-At<=1800 && At<=now+5 && (Reset==null||Reset>now);
    public string Label=>Minutes==10080?"周额度":Minutes%60==0?$"{Minutes/60} 小时":$"{Minutes} 分钟";
    public string Remaining=>$"{100-Used:0.#}%";
}
public sealed record MeterTurn(Guid Thread,Guid Id,string Name,double Start,double? End,string Phase,TokenUsage Count,
                               string Model="",string Effort="",string Speed="",string Project="",Guid? ParentTurn=null,Guid? RootTurn=null,string Account="");
public readonly record struct UsagePoint(Guid Thread,Guid Turn,double At,TokenUsage Count,string Provider);
public sealed record MeterReport(MeterTurn[] Turns,UsageWindowInfo[] Windows,long Unknown,bool Partial,int Projects=0) {
    public bool Restored {get;init;}
    public bool CacheFailed {get;init;}
    public int Recovered {get;init;}
    public int Issues {get;init;}
    public int Compared {get;init;}
    public int Conflicts {get;init;}
    public UsagePoint[] Points {get;init;}=[];
    public string[] Names {get;init;}=[];
    public UsageWindowInfo[] History {get;init;}=[];
    public Dictionary<Guid,Guid> Parents {get;init;}=new();
    public static MeterReport Empty=>new(Array.Empty<MeterTurn>(),Array.Empty<UsageWindowInfo>(),0,false);
    public MeterTurn? Find(Job row)=>row.ConversationId!=null && Guid.TryParse(row.ConversationId,out var t)
        && row.Id.StartsWith("codex-turn-") && Guid.TryParse(row.Id.AsSpan(11),out var id)
        ? Turns.FirstOrDefault(x=>x.Thread==t && x.Id==id):null;
    public UsageWindowInfo? Lowest(double now)=>Windows.Where(x=>x.Fresh(now)).OrderByDescending(x=>x.Used).FirstOrDefault();
}

// A separate instance is owned by the usage worker. It never shares turn, notice or phone state.
public sealed partial class CodexReader {
    readonly Dictionary<Guid,MeterFile> meters=new();
    string meteredFolder="";
    List<ThreadInfo>? meterIndex;
    double indexTime;
    int round;
    public void ClearUsage() {catalog=null;meters.Clear();meteredFolder="";meterIndex=null;indexTime=0;round=0;}
    public static bool SameArea(string a,string b){
        static int Area(string path){
            string s=path.ToLowerInvariant();
            return (new[]{"分区A","甲组","A组项目","groupa"}.Any(s.Contains)?1:0) |
                   (new[]{"分区B","乙组","groupb"}.Any(s.Contains)?2:0);
        }
        return Area(a)!=3 && Area(a)==Area(b);
    }
    static string MeterPartitionSql(UsagePartition area){
        const string groupa="(instr(t.cwd,'分区A')>0 OR instr(t.cwd,'甲组')>0 OR instr(t.cwd,'A组项目')>0 OR instr(lower(t.cwd),'groupa')>0)";
        const string groupb="(instr(t.cwd,'分区B')>0 OR instr(t.cwd,'乙组')>0 OR instr(lower(t.cwd),'groupb')>0)";
        return area switch {
            UsagePartition.General=>$"NOT {groupa} AND NOT {groupb}",
            UsagePartition.GroupA=>$"{groupa} AND NOT {groupb}",
            UsagePartition.GroupB=>$"{groupb} AND NOT {groupa}",
            _=>throw new InvalidDataException()
        };
    }
    static bool MeterDirectory(string path,string home) {
        if(path.Equals(home,PathCase)||home.StartsWith(path+Path.DirectorySeparatorChar,PathCase)||
           Path.GetPathRoot(path)==path || path.Any(char.IsControl))return false;
        var workspace=Path.Combine(home,"Projects");
        var common=new[]{workspace,Path.Combine(workspace,"idea"),Path.Combine(workspace,"Orca"),Path.Combine(workspace,"Orca","项目入口")};
        if(common.Any(p=>path.Equals(p,PathCase)))return false;
        return !Directory.Exists(path) || Supported.DirectoryOK(path);
    }
    static string ProjectKey(string directory,string home) {
        var workspace=Path.Combine(home,"Projects");
        var entry=Path.Combine(workspace,"Orca","项目入口");
        if(!string.Equals(Path.GetDirectoryName(directory),entry,PathCase))return directory;
        var name=Path.GetFileName(directory);
        return Path.Combine(workspace,name=="任务岛"?"任务桌宠":name);
    }
    sealed class MeterFile {
        public readonly Dictionary<(int,long),UsageWindowInfo> History=new();
        public string Provider="",Account="";
        public readonly List<UsagePoint> Points=new();
        public long Size,Offset;
        public DateTime Created,Modified;
        public string Path="",Project="";
        public bool Checked,Issue;
        public int Recovered;
        public bool Oversize,InvalidArchive;
        public Guid? Active;
        public TokenUsage? Previous;
        public long Unknown;
        long lastSample,lastBoundary;
        public readonly Dictionary<Guid,MeterTurn> Turns=new();
        public readonly Dictionary<int,UsageWindowInfo> Windows=new();
        public readonly HashSet<(long,long,long,long)> Seen=new();
        static JsonElement Get(JsonElement obj,string key)=>obj.ValueKind==JsonValueKind.Object && obj.TryGetProperty(key,out var v)?v:default;
        static string Str(JsonElement obj,string key)=>Get(obj,key) is {ValueKind:JsonValueKind.String} v ? v.GetString()??"":"";
        public void Consume(ReadOnlyMemory<byte> line,Guid thread,string name) {
            var head=line.Span[..Math.Min(190,line.Length)];
            if(head.IndexOf("\"event_msg\""u8)<0 && head.IndexOf("\"turn_context\""u8)<0)return;
            try {
                using var json=JsonDocument.Parse(line);
                var obj=json.RootElement;
                if(Get(obj,"timestamp") is not {ValueKind:JsonValueKind.String} ts || !ts.TryGetDateTimeOffset(out var date))return;
                double at=date.ToUnixTimeMilliseconds()/1000d;
                var p=Get(obj,"payload");
                var kind=Str(obj,"type");
                bool validId=Guid.TryParse(Str(p,"turn_id"),out var id) && id!=Guid.Empty;
                bool badId=!validId && Get(p,"turn_id").ValueKind is not (JsonValueKind.Null or JsonValueKind.Undefined);
                if(kind=="turn_context" && id==Active && Turns.TryGetValue(id,out var row)){
                    Turns[id]=row with {Model=DisplayModel(Str(p,"model"))??"",Effort=DisplayModel(Str(p,"effort"))??"",Speed=DisplayModel(Str(p,"service_tier"))??""};
                    return;
                }
                if(kind!="event_msg")return;
                kind=Str(p,"type");
                if(kind=="task_started"){
                    if(Turns.ContainsKey(id)||date.UtcTicks<lastBoundary)return;
                    lastBoundary=date.UtcTicks;
                    if(Active is Guid prior)Turns[prior]=Turns[prior] with {Phase="结束未知"};
                    if(!validId){Active=null;return;}
                    Turns[id]=new(thread,id,name,at,null,"进行中",TokenUsage.Zero,Project:Project,
                        ParentTurn:Guid.TryParse(Str(p,"parent_turn_id"),out var pt)?pt:null,
                        RootTurn:Guid.TryParse(Str(p,"root_turn_id"),out var rt)?rt:null,Account:Account);Active=id;return;
                }
                if(kind is "task_complete" or "turn_aborted"){
                    if(Active==id && date.UtcTicks>=lastBoundary) {lastBoundary=date.UtcTicks;Turns[id]=Turns[id] with {End=at,Phase=kind=="task_complete"?"已完成":"已中止"};Active=null;}
                    return;
                }
                if(kind!="token_count")return;
                var limits=Get(p,"rate_limits");
                foreach(string key in new[]{"primary","secondary"}){
                    var win=Get(limits,key);
                    if(Get(win,"window_minutes") is not {ValueKind:JsonValueKind.Number} mins || !mins.TryGetInt32(out var minutes) || minutes<=0)continue;
                    if(Get(win,"used_percent") is not {ValueKind:JsonValueKind.Number} percent || !percent.TryGetDouble(out double used) || used<0 || used>100)continue;
                    long? reset=Get(win,"resets_at") is {ValueKind:JsonValueKind.Number} r && r.TryGetInt64(out long time) && time is >0 and <4102444800 ? time:null;
                    var point=new UsageWindowInfo(minutes,used,reset,at,DisplayModel(Str(limits,"plan_type"))??"未知",Account);
                    if(double.IsFinite(used))History[(minutes,(long)(at*1000))]=point;else continue;
                    if(!Windows.TryGetValue(minutes,out var existing)||existing.At<=at)
                        Windows[minutes]=new(minutes,used,reset,at,DisplayModel(Str(limits,"plan_type"))??"未知",Account);
                }
                var info=Get(p,"info");
                if(TokenUsage.Parse(Get(info,"total_token_usage")) is not TokenUsage total)return;
                var last=TokenUsage.Parse(Get(info,"last_token_usage"));
                if(date.UtcTicks<lastSample||!Seen.Add((date.UtcTicks,total.Input,total.Output,last?.Total??-1)))return;
                lastSample=date.UtcTicks;
                if(Previous==total)return;
                var delta=Previous.HasValue?total.Delta(Previous.Value):null;Previous=total;
                if(delta==null){
                    if(last==null||last.Value.Input>total.Input||last.Value.Output>total.Output)return;
                    delta=last;
                } else if(last.HasValue && (delta.Value.Input!=last.Value.Input || delta.Value.Output!=last.Value.Output)){
                    if(delta.Value.Delta(last.Value) is not TokenUsage gap){Unknown+=delta.Value.Total;return;}
                    Unknown+=gap.Total;delta=last;
                }
                if(badId || Active is not Guid turn || (id!=Guid.Empty && turn!=id) || at<Turns[turn].Start){Unknown+=delta.Value.Total;return;}
                Points.Add(new(thread,turn,at,delta.Value,Provider));
                Turns[turn]=Turns[turn] with {Count=Turns[turn].Count+delta.Value};
            }catch(JsonException){/* A damaged payload cannot terminate detection. */}
        }
        public void ReadMore(string path,Guid id,string name,long limit) {
            using var f=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete);
            if(path.EndsWith(".zst",StringComparison.OrdinalIgnoreCase)){
                using var stream=new ZstdSharp.DecompressionStream(f);
                var chunk=new byte[65536];var buffer=new byte[131072];
                int len=0,nread;long expanded=0;
                while((nread=stream.Read(chunk))>0){
                    if((expanded+=nread)>512L*1024*1024)throw new InvalidDataException();
                    for(int j=0;j<nread;j++){
                        if(chunk[j]==10){
                            if(len<=buffer.Length)Consume(buffer.AsMemory(0,len),id,name);
                            len=0;
                        }else if(len<buffer.Length)buffer[len++]=chunk[j];else len=buffer.Length+1;
                    }
                }
                if(len>0&&len<=buffer.Length)Consume(buffer.AsMemory(0,len),id,name);
                Offset=Size;return;
            }
            f.Position=Offset;
            var bytes=ArrayPool<byte>.Shared.Rent(256*1024);
            var line=ArrayPool<byte>.Shared.Rent(128*1024);
            try {
                int filled=0;
                long end=Math.Min(Size,Offset+limit);
                while(f.Position<end){
                    int n=f.Read(bytes,0,(int)Math.Min(bytes.Length,end-f.Position));
                    if(n==0)break;
                    int pos=0;
                    while(pos<n){
                        int nl=Array.IndexOf(bytes,(byte)10,pos,n-pos);
                        int count=(nl<0?n:nl)-pos;
                        if(count+filled>128*1024)Oversize=true;
                        if(!Oversize){Array.Copy(bytes,pos,line,filled,count);filled+=count;}
                        if(nl<0){if(Oversize)Offset=f.Position;break;}
                        if(!Oversize)Consume(line.AsMemory(0,filled),id,name);
                        filled=0;Oversize=false;pos=nl+1;Offset=f.Position-n+pos;
                    }
                }
            }finally{
                ArrayPool<byte>.Shared.Return(bytes,true);ArrayPool<byte>.Shared.Return(line,true);
            }
        }
    }
    public MeterReport ReadUsage(string home,string folder,double now,UsagePartition? automatic=null,string[]? extra=null,string[]? aliases=null) {
        var root=LocalPath(automatic.HasValue ? home:folder);
        if(root==null || (!automatic.HasValue && (!Supported.DirectoryOK(root) || root.Equals(home,PathCase))))throw new InvalidDataException();
        var folders=new HashSet<string>(StringComparer.OrdinalIgnoreCase){root};
        if(!automatic.HasValue){
            foreach(var f in (extra??[]).Concat(aliases??[])){
                if(!Supported.DirectoryOK(f)||!SameArea(root,f)||folders.Count>=32)throw new InvalidDataException();
                folders.Add(f);
            }
        }
        string Project(string path)=>ProjectKey(!automatic.HasValue && (aliases??[]).Contains(path,StringComparer.OrdinalIgnoreCase)?root:path,home);
        var mode=automatic.HasValue ? "auto/"+automatic+"/"+root:"manual/"+string.Join("|",folders)+"#"+string.Join("|",aliases??[]);
        if(!mode.Equals(meteredFolder,PathCase)){ClearUsage();meteredFolder=mode;}
        var codex=Path.Combine(home,".codex");
        var index=Path.Combine(codex,"state_5.sqlite");
        if(!Directory.Exists(codex)||IsLink(codex)||!File.Exists(index)||IsLink(index))throw new InvalidDataException();
        Partial=false;
        if(meterIndex==null||!automatic.HasValue||now<indexTime||now-indexTime>=12) {
            catalog=null;meterIndex=folders.SelectMany(f=>Index(index,f,false,now,true,automatic)).ToList();
            indexTime=now;
        }
        var rows=meterIndex;
        var labels=new Dictionary<string,string>(StringComparer.OrdinalIgnoreCase);
        var byName=new HashSet<string>(StringComparer.OrdinalIgnoreCase);
        foreach(var key in rows.Select(t=>Project(t.Folder)).Distinct(StringComparer.OrdinalIgnoreCase).OrderBy(k=>k,StringComparer.OrdinalIgnoreCase)){
            var candidate=Path.GetFileName(key);
            var name=Job.Safe(candidate=="任务桌宠"?"任务岛":candidate,"未命名项目");
            var label=name;int n=2;
            while(!byName.Add(label))label=name+" ("+(n++)+")";
            labels[key]=label;
        }
        int position=0;
        int offset=round;
        if(rows.Count>0)round=(round+48)%rows.Count;
        var visible=new List<MeterFile>();
        long remaining=16*1024*1024;
        var keep=new HashSet<Guid>();
        foreach(var t in rows){
            int i=position++;
            var project=labels[Project(t.Folder)];
            // Probe the most recent sessions and rotate over the rest. New sessions and
            // unfinished backfills are never deferred behind the rotation.
            if(automatic.HasValue && i>=24 && (i-offset+rows.Count)%rows.Count>=48 &&
               meters.TryGetValue(t.Id,out var cached) && !cached.InvalidArchive && cached.Offset==cached.Size &&
               cached.Project==project && cached.Path.Equals(t.File,PathCase)) {
                if(keep.Add(t.Id))visible.Add(cached);
                continue;
            }
            try {
                var path=LocalPath(t.File);
                if(path!=null && path.EndsWith(".jsonl",StringComparison.OrdinalIgnoreCase)){
                    var parentDir=Path.GetDirectoryName(path)!;
                    bool allowed=new[]{"sessions","archived_sessions"}.Select(n=>Path.Combine(codex,n))
                        .Any(s=>Directory.Exists(s)&&!IsLink(s)&&(parentDir.Equals(s,PathCase)||IsChild(parentDir,s)));
                    if(!allowed){Partial=true;continue;}
                    if(!File.Exists(path))path+=".zst";
                }
                if(path==null || !Regex.IsMatch(Path.GetFileName(path),@"^rollout-.*-"+t.Id.ToString("D")+@"(?:_[0-9a-f-]{36})?\.jsonl(?:\.zst)?$",RegexOptions.IgnoreCase)
                    || !new[]{"sessions","archived_sessions"}.Select(n=>Path.Combine(codex,n)).Any(s=>Directory.Exists(s)&&!IsLink(s)&&IsChild(path,s))) {
                    Partial=true;continue;
                }
                bool compressed=path.EndsWith(".zst",StringComparison.OrdinalIgnoreCase);
                if(!keep.Add(t.Id))continue;
                var meta=new FileInfo(path);
                if(!meters.TryGetValue(t.Id,out var file) || file.Path!=path || file.Project!=project || meta.CreationTimeUtc!=file.Created ||
                   meta.Length<file.Size || (meta.Length==file.Size && file.Modified!=meta.LastWriteTimeUtc))
                    meters[t.Id]=file=new MeterFile{Path=path,Created=meta.CreationTimeUtc,Project=project};
                if(compressed && file.Size!=meta.Length)meters[t.Id]=file=new MeterFile{Path=path,Created=meta.CreationTimeUtc,Project=project};
                if(file.InvalidArchive && file.Size==meta.Length && file.Modified==meta.LastWriteTimeUtc){Partial=true;continue;}
                if(file.Size!=meta.Length || file.Offset<file.Size) {
                    file.Size=meta.Length;file.Modified=meta.LastWriteTimeUtc;
                    if(remaining>=262144) {
                        long before=file.Offset;
                        file.Provider=t.Provider;
                        file.Account=string.IsNullOrEmpty(t.Account)?"":Convert.ToHexString(System.Security.Cryptography.SHA256.HashData(System.Text.Encoding.UTF8.GetBytes(t.Account)));
                        try{file.ReadMore(path,t.Id,Job.Safe(t.Name,"Codex 对话"),Math.Min(remaining,4*1024*1024));}
                        catch(Exception) when(compressed){file.InvalidArchive=true;Partial=true;continue;}
                        remaining-=file.Offset-before;
                    }
                    if(file.Offset<file.Size)Partial=true;
                }
                if(!file.Checked&&file.Offset==file.Size&&file.Size>0){
                    file.Checked=true;
                    try{Recover(file,t,path,codex);}catch(Exception){file.Issue=true;}
                }
                visible.Add(file);
            } catch(Exception ex) when(ex is IOException or UnauthorizedAccessException or ArgumentException){Partial=true;}
        }
        RestoreParents(codex,rows,visible,keep);
        foreach(var old in meters.Keys.Where(k=>!keep.Contains(k)).ToArray())meters.Remove(old);
        var latest=visible.OrderByDescending(f=>f.Windows.Values.Select(w=>w.At).DefaultIfEmpty().Max()).FirstOrDefault();
        var current=latest?.Windows.Values.ToArray()??Array.Empty<UsageWindowInfo>();
        var stamp=current.Select(q=>q.At).DefaultIfEmpty().Max();
        var visibleSet=visible.ToHashSet();
        var comparisons=rows.Where(t=>t.Expected.HasValue&&meters.TryGetValue(t.Id,out var f)&&f.Previous.HasValue&&visibleSet.Contains(f)).ToArray();
        return new(visible.SelectMany(f=>f.Turns.Values).OrderByDescending(t=>t.Start).ToArray(),
            current.Where(q=>q.At==stamp).OrderBy(w=>w.Minutes).ToArray(),visible.Sum(f=>f.Unknown),Partial,labels.Count){
                Recovered=visible.Sum(f=>f.Recovered),Issues=visible.Count(f=>f.Issue),
                Compared=comparisons.Length,Conflicts=comparisons.Count(t=>t.Expected!=meters[t.Id].Previous!.Value.Total),
                Points=visible.SelectMany(f=>f.Points).ToArray(),
                Names=labels.Values.ToArray(),
                History=visible.SelectMany(f=>f.History.Values).Distinct().OrderBy(w=>w.At).ToArray(),
                Parents=rows.Where(r=>r.Parent.HasValue && keep.Contains(r.Parent.Value)).DistinctBy(r=>r.Id).ToDictionary(r=>r.Id,r=>r.Parent!.Value)
            };
    }
}
