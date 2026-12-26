using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Text.Json;
namespace TaskIsland;
public sealed partial class CodexReader {
    sealed record Segment(string Path,long Ordinal,long Cut,DateTimeOffset Time);
    static IEnumerable<byte[]> Lines(string path){
        using var f=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete);
        using Stream input=path.EndsWith(".zst",StringComparison.OrdinalIgnoreCase)?new ZstdSharp.DecompressionStream(f):f;
        using var line=new MemoryStream();
        var buf=new byte[65536];long total=0;int n;
        while((n=input.Read(buf))>0){
            if((total+=n)>512L*1024*1024)throw new InvalidDataException();
            int start=0;
            for(int i=0;i<n;i++)if(buf[i]==10){
                line.Write(buf,start,i-start);
                yield return line.ToArray();
                line.SetLength(0);start=i+1;
            }
            line.Write(buf,start,n-start);
            if(line.Length>2*1024*1024)throw new InvalidDataException();
        }
        if(line.Length>0)throw new InvalidDataException();
    }
    static Segment Header(string path,ThreadInfo t){
        using var doc=JsonDocument.Parse(Lines(path).First());
        var obj=doc.RootElement;var p=obj.GetProperty("payload");
        if(obj.GetProperty("type").GetString()!="session_meta"||p.GetProperty("id").GetGuid()!=t.Id||
           p.GetProperty("creator_account_id").GetString()!=t.Account||
           !string.Equals(LocalPath(p.GetProperty("cwd").GetString()!),t.Folder,PathCase)||
           p.GetProperty("thread_source").GetString()!="user"||
           p.TryGetProperty("parent_thread_id",out var parent)&&parent.ValueKind!=JsonValueKind.Null)throw new InvalidDataException();
        long ordinal=obj.TryGetProperty("ordinal",out var num)?num.GetInt64():0;
        long cut=0;
        if(p.TryGetProperty("history_base",out var b)&&b.ValueKind!=JsonValueKind.Null){
            cut=b.GetProperty("end_byte_offset").GetInt64();
            if(cut<=0||ordinal<=0||b.GetProperty("end_ordinal_exclusive").GetInt64()!=ordinal||
               b.GetProperty("thread_id").GetGuid()!=t.Id)throw new InvalidDataException();
        }else if(ordinal!=0)throw new InvalidDataException();
        return new(path,ordinal,cut,obj.GetProperty("timestamp").GetDateTimeOffset());
    }
    ILookup<Guid,string>? catalog;
    IEnumerable<string> Parts(string codex,Guid id){
        if(catalog==null){
            var entries=new List<(Guid Id,string Path)>();
            var options=new EnumerationOptions{RecurseSubdirectories=true,MaxRecursionDepth=5,IgnoreInaccessible=true,
                AttributesToSkip=FileAttributes.Hidden|FileAttributes.System|FileAttributes.ReparsePoint};
            foreach(var name in new[]{"sessions","archived_sessions"}){
                var root=Path.Combine(codex,name);
                if(!Directory.Exists(root)||IsLink(root))continue;
                foreach(var f in Directory.EnumerateFiles(root,"rollout-*.jsonl*",options)){
                    var match=System.Text.RegularExpressions.Regex.Match(Path.GetFileName(f),@"-([a-fA-F0-9-]{36})(?:_[a-fA-F0-9-]{36})?\.jsonl(?:\.zst)?$");
                    if(match.Success&&Guid.TryParse(match.Groups[1].Value,out var g))entries.Add((g,f));
                }
            }
            catalog=entries.ToLookup(x=>x.Id,x=>x.Path);
        }
        return catalog[id].Where(p=>new[]{"sessions","archived_sessions"}.Select(n=>Path.Combine(codex,n))
            .Any(s=>Directory.Exists(s)&&!IsLink(s)&&IsChild(p,s)));
    }
    void RestoreParents(string codex,List<ThreadInfo> rows,List<MeterFile> visible,HashSet<Guid> keep){
        var indexed=rows.Select(t=>t.Id).ToHashSet();
        var active=visible.ToHashSet();
        foreach(var group in rows.Where(t=>t.Parent is Guid id&&!indexed.Contains(id)&&!string.IsNullOrEmpty(t.Account)).GroupBy(t=>t.Parent!.Value)){
            var child=group.First();
            if(!meters.TryGetValue(child.Id,out var owner)||!active.Contains(owner)||owner.Offset!=owner.Size)continue;
            if(meters.TryGetValue(group.Key,out var saved)&&saved.Project==owner.Project&&saved.Account==owner.Account){
                keep.Add(group.Key);visible.Add(saved);continue;
            }
            try{
                var roots=new HashSet<Guid>();
                foreach(var item in group){
                    if(item.Account!=child.Account||!item.Folder.Equals(child.Folder,PathCase)||!meters.TryGetValue(item.Id,out var data)||!active.Contains(data))throw new InvalidDataException();
                    using var meta=JsonDocument.Parse(Lines(data.Path).First());
                    var p=meta.RootElement.GetProperty("payload");
                    if(meta.RootElement.GetProperty("type").GetString()!="session_meta"||p.GetProperty("id").GetGuid()!=item.Id||
                       p.GetProperty("parent_thread_id").GetGuid()!=group.Key||p.GetProperty("creator_account_id").GetString()!=child.Account||
                       !string.Equals(LocalPath(p.GetProperty("cwd").GetString()!),child.Folder,PathCase))throw new InvalidDataException();
                    foreach(var turn in data.Turns.Values)if(turn.RootTurn is Guid g&&g!=turn.Id)roots.Add(g);
                }
                if(roots.Count==0)continue;
                var path=Parts(codex,group.Key).Single();
                var parent=child with{Id=group.Key,Parent=null,File=path};
                if(Header(path,parent).Ordinal!=0)throw new InvalidDataException();
                var f=new MeterFile{Project=owner.Project,Provider=owner.Provider,Account=owner.Account,Path=path};
                long ordinal=0;
                foreach(var line in Lines(path)){
                    using var doc=JsonDocument.Parse(line);
                    if(doc.RootElement.GetProperty("ordinal").GetInt64()!=ordinal++)throw new InvalidDataException();
                    if(doc.RootElement.GetProperty("type").GetString()=="turn_context"&&doc.RootElement.GetProperty("payload").TryGetProperty("cwd",out var cwd)&&
                       !string.Equals(LocalPath(cwd.GetString()!),child.Folder,PathCase))throw new InvalidDataException();
                    f.Consume(line,group.Key,"补回的历史任务");
                }
                if(f.Active!=null||f.Unknown!=0||!roots.IsSubsetOf(f.Turns.Keys)||f.Previous?.Total!=f.Points.Sum(x=>x.Count.Total))throw new InvalidDataException();
                f.Recovered=f.Turns.Count;f.Size=f.Offset=new FileInfo(path).Length;f.Created=File.GetCreationTimeUtc(path);f.Modified=File.GetLastWriteTimeUtc(path);
                meters[group.Key]=f;keep.Add(group.Key);visible.Add(f);
            }catch(Exception){owner.Issue=true;}
        }
    }
    void Recover(MeterFile file,ThreadInfo t,string path,string codex){
        if(t.Parent!=null||string.IsNullOrEmpty(t.Account))return;
        var candidates=Parts(codex,t.Id).Where(p=>!p.Equals(path,PathCase)).Take(33).ToArray();
        if(candidates.Length==0)return;
        if(candidates.Length>32)throw new InvalidDataException();
        var current=Header(path,t);
        var chain=candidates.Select(p=>Header(p,t)).OrderBy(s=>s.Time).Append(current).ToArray();
        bool branch=current.Ordinal==0;
        if(chain[0].Ordinal!=0||branch&&chain.Length!=2)throw new InvalidDataException();
        var recovered=new MeterFile{Project=file.Project,Provider=t.Provider,Account=file.Account};
        long ordinal=0;
        for(int i=0;i<chain.Length-1;i++){
            var prior=chain[i];var next=chain[i+1];
            if(next.Time<=prior.Time||prior.Ordinal!=ordinal)throw new InvalidDataException();
            long bytes=0;
            foreach(var line in Lines(prior.Path)){
                using var doc=JsonDocument.Parse(line);
                var obj=doc.RootElement;
                if(obj.GetProperty("ordinal").GetInt64()!=ordinal++||obj.GetProperty("timestamp").GetDateTimeOffset()>next.Time)throw new InvalidDataException();
                bytes+=line.Length+1;
                recovered.Consume(line,t.Id,"补回的历史任务");
                if(!branch&&ordinal==next.Ordinal)break;
            }
            if(!branch&&(bytes!=next.Cut||ordinal!=next.Ordinal))throw new InvalidDataException();
        }
        if(recovered.Active!=null||recovered.Unknown!=0||recovered.Previous is not TokenUsage total||
           total.Total!=recovered.Points.Sum(p=>p.Count.Total)||total.Total<=0)throw new InvalidDataException();
        if(branch){
            if(file.Turns.Keys.Intersect(recovered.Turns.Keys).Any())throw new InvalidDataException();
        }else if(file.Previous is not TokenUsage end||end.Total-file.Points.Sum(p=>p.Count.Total)-file.Unknown!=total.Total)throw new InvalidDataException();
        if(file.Turns.Keys.Intersect(recovered.Turns.Keys).Any())throw new InvalidDataException();
        foreach(var pair in recovered.Turns)file.Turns.Add(pair.Key,pair.Value);
        file.Points.AddRange(recovered.Points);
        foreach(var pair in recovered.History)file.History.TryAdd(pair.Key,pair.Value);
        file.Recovered=recovered.Turns.Count;
    }
}
