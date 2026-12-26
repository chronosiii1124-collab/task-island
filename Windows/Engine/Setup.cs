using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Runtime.InteropServices;
using System.Text.Json;
namespace TaskIsland;

internal sealed record Suggestion(string Folder,string App,double Seen);
public sealed partial class CodexReader {
    internal static List<Suggestion> Suggestions(string home,UsagePartition area,double now){
        var result=new List<Suggestion>();
        void Add(string? raw,string app,double when){
            var path=Projects.Normalize(raw);
            if(path==null||when<now-30*86400||when>now+60||!double.IsFinite(when))return;
            if(!SameArea(path,area switch{UsagePartition.General=>"",UsagePartition.GroupA=>"groupa",_=>"groupb"}))return;
            if(!Supported.DirectoryOK(path)||!MeterDirectory(path,home))return;
            result.Add(new(path,app,when));
        }
        void IndexRows(string path,string sql,bool ag){
            IntPtr db=0,st=0;
            try{
                if(!Supported.DirectoryOK(Path.GetDirectoryName(path))||!File.Exists(path)||IsLink(path)||sqlite3_open_v2(path,out db,1,0)!=0)return;
                sqlite3_busy_timeout(db,150);
                if(sqlite3_prepare_v2(db,sql,-1,out st,0)!=0)return;
                string Text(int col)=>Marshal.PtrToStringUTF8(sqlite3_column_text(st,col))??"";
                while(sqlite3_step(st)==100){
                    if(!double.TryParse(Text(2),System.Globalization.NumberStyles.Float,System.Globalization.CultureInfo.InvariantCulture,out var stamp))continue;
                    if(stamp>=1e11)stamp/=1000;
                    if(!ag)Add(Text(0),Text(1)=="orca_desktop"?"Orca":"Codex",stamp);
                    else try{
                        if(JsonSerializer.Deserialize<string[]>(Text(0)) is [var single])Add(single,"Antigravity",stamp);
                    }catch(JsonException){}
                }
            }catch(Exception){}
            finally{if(st!=0)sqlite3_finalize(st);if(db!=0)sqlite3_close(db);}
        }
        IndexRows(Path.Combine(home,".codex","state_5.sqlite"),
            $"SELECT t.cwd,t.originator,t.updated_at FROM threads t WHERE t.archived=0 AND t.thread_source='user' AND t.originator IN ('Codex Desktop','orca_desktop') AND ({MeterPartitionSql(area)}) ORDER BY t.updated_at DESC LIMIT 250",false);
        IndexRows(Path.Combine(home,".gemini","antigravity","conversation_summaries.db"),
            "SELECT workspace_uris,'',CASE WHEN typeof(last_modified_time) IN ('integer','real') THEN last_modified_time WHEN last_modified_time NOT GLOB '*[^0-9]*' THEN CAST(last_modified_time AS INTEGER) ELSE strftime('%s',last_modified_time) END AS stamp FROM conversation_summaries WHERE coalesce(nesting_depth,0)=0 ORDER BY stamp DESC LIMIT 150",true);
        var dsh=Path.Combine(home,".dsh","storages","session_projcache","sessions");
        try{
            if(Supported.DirectoryOK(dsh))
            foreach(var f in new DirectoryInfo(dsh).EnumerateFiles("session-*.json").Take(1000)
                .Where(f=>!f.Attributes.HasFlag(FileAttributes.ReparsePoint)&&f.Length<=8388608)
                .OrderByDescending(f=>f.LastWriteTimeUtc).Take(32)){
                try{
                    var stamp=new DateTimeOffset(f.LastWriteTimeUtc).ToUnixTimeSeconds();
                    if(stamp<now-30*86400)continue;
                    using var stream=f.OpenRead();
                    using var json=JsonDocument.Parse(stream);
                    Add(json.RootElement.GetProperty("record").GetProperty("identity").GetProperty("cwd").GetString(),"DeepSeek Harness",stamp);
                }catch(Exception){}
            }
        }catch(Exception){}
        return result.OrderByDescending(x=>x.Seen).DistinctBy(x=>(x.Folder.ToUpperInvariant(),x.App)).ToList();
    }
}

internal static class FirstSetup {
    public static void Apply(Preferences prefs,string folder,IEnumerable<string> choices,bool usage){
        var names=choices.Distinct().ToArray();
        if(names.Length==0||names.Any(n=>!Supported.Names.Contains(n))||!Supported.DirectoryOK(folder))throw new ArgumentException();
        if(prefs.Apps.Count!=0||!string.IsNullOrEmpty(prefs.Workspace))throw new InvalidOperationException();
        prefs.ChangeWorkspace(folder);
        prefs.Apps=names.Select(name=>new Source(name+".exe",name,Controls:name=="Muse")).ToList();
        prefs.UsageAllProjects=false;prefs.UsageFolder=prefs.Workspace;prefs.UsageEnabled=usage;
        prefs.UsageAliases=[];prefs.UsageExtra=[];prefs.SetupPending=false;
    }
}
