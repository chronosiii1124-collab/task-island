using System;
using System.IO;
using System.Collections.Generic;
using System.Linq;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
namespace TaskIsland;
public sealed partial class CodexReader {
    internal record OrcaLink(Guid Id,string? Title);
    internal static Dictionary<Guid,OrcaLink> OrcaMap(string path,List<Guid> ids){
        var result=new Dictionary<Guid,OrcaLink>();
        if(ids.Count==0||ids.Count>64||!File.Exists(path))return result;
        IntPtr db=0,st=0;
        try{
            if(IsLink(path)||!Supported.DirectoryOK(Path.GetDirectoryName(path))||sqlite3_open_v2(path,out db,1,0)!=0)return result;
            sqlite3_busy_timeout(db,100);
            var sql="""
                SELECT session_id,json_extract(record_json,'$.providerHandleChain[#-1].handle.threadId'),
                  substr(json_extract(record_json,'$.conversationName'),1,120)
                FROM agent_session_records WHERE json_valid(record_json)
                  AND json_extract(record_json,'$.provider')='codex'
                  AND json_extract(record_json,'$.location.executionHostId')='local'
                  AND json_extract(record_json,'$.providerHandleChain[#-1].handle.provider')='codex'
                  AND lower(json_extract(record_json,'$.providerHandleChain[#-1].handle.threadId')) IN (
                """+string.Join(",",ids.Select(_=>"?"))+")";
            if(sqlite3_prepare_v2(db,sql,-1,out st,0)!=0)return result;
            for(int i=0;i<ids.Count;i++)if(sqlite3_bind_text(st,i+1,ids[i].ToString(),-1,-1)!=0)return new();
            var seen=new HashSet<Guid>();
            string? Col(int i)=>Marshal.PtrToStringUTF8(sqlite3_column_text(st,i));
            int rc;
            while((rc=sqlite3_step(st))==100){
                if(!Guid.TryParse(Col(1),out var thread))continue;
                if(!seen.Add(thread)||!Guid.TryParse(Col(0),out var session)||session==Guid.Empty){result.Remove(thread);continue;}
                result[thread]=new(session,Col(2));
            }
            return rc==101?result:new();
        }catch(Exception){return new();}
        finally{if(st!=0)sqlite3_finalize(st);if(db!=0)sqlite3_close(db);}
    }

    internal sealed class UsageStore {
        readonly string path;
        string lastKey="",lastDigest="";
        static string Hash(string text)=>Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(text)));
        internal UsageStore(string dir,string scope){
            if(!Path.IsPathFullyQualified(dir))throw new IOException();
            Directory.CreateDirectory(dir);
            if(!Supported.DirectoryOK(dir))throw new IOException();
            path=Path.Combine(dir,Hash(scope)+".sqlite");
        }
        string? Run(string sql,params string[] args){
            IntPtr db=0,st=0;
            try{
                if(File.Exists(path)&&IsLink(path)||sqlite3_open_v2(path,out db,6,0)!=0)throw new IOException();
                sqlite3_busy_timeout(db,300);
                if(sqlite3_prepare_v2(db,sql,-1,out st,0)!=0)throw new IOException();
                for(int i=0;i<args.Length;i++)if(sqlite3_bind_text(st,i+1,args[i],-1,-1)!=0)throw new IOException();
                return sqlite3_step(st) switch {100=>Marshal.PtrToStringUTF8(sqlite3_column_text(st,0)),101=>null,_=>throw new IOException()};
            }finally{if(st!=0)sqlite3_finalize(st);if(db!=0)sqlite3_close(db);}
        }
        public void Clear(){
            if(File.Exists(path))Run("DELETE FROM snapshots");
            lastDigest=lastKey="";
        }
        public MeterReport? Load(){
            if(!File.Exists(path))return null;
            var json=Run("SELECT data FROM snapshots WHERE id=1");
            if(json==null)return null;
            var r=JsonSerializer.Deserialize<MeterReport>(json);
            return r==null?null:r with{Partial=true,Windows=[],Restored=true};
        }
        public void Save(MeterReport r){
            if(r.Partial||r.Turns.Length==0)return;
            var key=$"{r.Turns.Length}/{r.Points.Length}/{r.History.Length}/{r.Unknown}/{r.Parents.Count}/{r.Turns.Sum(t=>t.Count.Total)}/{r.Turns.Count(t=>t.End.HasValue)}/{r.History.LastOrDefault()}";
            if(lastKey==key&&File.Exists(path))return;
            string Label(string project)=>System.Text.RegularExpressions.Regex.IsMatch(project,@"^项目 [0-9A-F]{10}$")?project:"项目 "+Hash(project)[..10];
            var safe=r with{Turns=r.Turns.Select(t=>t with{Name="历史任务 "+t.Id.ToString("N")[..8],Project=Label(t.Project)}).ToArray(),Names=r.Names.Select(Label).ToArray()};
            string json=JsonSerializer.Serialize(safe);
            string digest=Hash(json);
            if(digest!=lastDigest||!File.Exists(path)){
                Run("CREATE TABLE IF NOT EXISTS snapshots(id INTEGER PRIMARY KEY,data TEXT NOT NULL)");
                Run("INSERT OR REPLACE INTO snapshots VALUES(1,?)",json);
            }
            lastDigest=digest;lastKey=key;
        }
    }
    internal static string CacheScope(UsagePartition? zone,string folder,string[]? extra,string[]? aliases)=>
        zone.HasValue?"auto-"+zone:JsonSerializer.Serialize(new{folder,extra,aliases});
    UsageStore? store;
    string currentScope="";
    MeterReport? previous;
    public MeterReport Persistent(string dir,string home,string folder,double now,UsagePartition? zone,string[]? extra,string[]? aliases){
        var scope=CacheScope(zone,folder,extra,aliases);
        if(store==null||currentScope!=scope){
            previous=null;store=null;currentScope=scope;
            try{store=new(dir,scope);previous=store.Load();}catch(Exception){store=null;}
        }
        MeterReport live;
        try{live=ReadUsage(home,folder,now,zone,extra,aliases);}
        catch(Exception) when(previous!=null){return previous with{Partial=true,Restored=true,Windows=[]};}
        if(previous!=null){
            var missing=previous.Turns.Where(t=>t.End.HasValue).ExceptBy(live.Turns.Select(t=>(t.Thread,t.Id)),t=>(t.Thread,t.Id)).ToArray();
            if(missing.Length>0){
                var keys=missing.Select(t=>(t.Thread,t.Id)).ToHashSet();
                live=live with{Turns=live.Turns.Concat(missing).OrderByDescending(t=>t.Start).ToArray(),
                    Points=live.Points.Concat(previous.Points.Where(p=>keys.Contains((p.Thread,p.Turn)))).ToArray(),
                    History=live.History.Union(previous.History).OrderBy(w=>w.At).ToArray(),
                    Parents=live.Parents.Concat(previous.Parents).DistinctBy(p=>p.Key).ToDictionary(p=>p.Key,p=>p.Value),
                    Restored=true};
            }
        }
        live=Analytics.DropInherited(live);
        if(store!=null)try{store.Save(live);}catch(Exception){store=null;}
        if(!live.Partial)previous=live;
        if(live.Restored&&live.Turns.Length>0)live=live with{Names=live.Names.Concat(live.Turns.Select(t=>t.Project)).Distinct().ToArray()};
        return live with{CacheFailed=store==null};
    }
    internal void Purge(string dir,string scope){
        new UsageStore(dir,scope).Clear();
        previous=null;store=null;ClearUsage();
    }
}
