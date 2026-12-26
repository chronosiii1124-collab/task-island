using System;
using System.IO;
using System.Linq;
using System.Collections.Generic;
using System.Text.Json;
using System.Runtime.InteropServices;


namespace TaskIsland;

// Windows 附带的 SQLite。只读打开摘要，无需拷贝用户数据库。
public static class SessionReader {
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)]
    static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)]string name,out IntPtr db,int flags,IntPtr vfs);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)]
    static extern int sqlite3_prepare_v2(IntPtr db,[MarshalAs(UnmanagedType.LPUTF8Str)]string query,int bytes,out IntPtr st,IntPtr tail);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr st);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr st);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr st,int col);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern double sqlite3_column_double(IntPtr st,int col);

    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)]
    static extern int sqlite3_busy_timeout(IntPtr db,int milliseconds);

    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)]
    static extern int sqlite3_bind_double(IntPtr st,int index,double value);

    public static List<Job> Antigravity(string file,string folder,double now,double since,bool children=false,ScanStats? stats=null) {
        stats??=new();
        if(File.GetAttributes(file).HasFlag(FileAttributes.ReparsePoint))throw new InvalidDataException();
        // Accept both SQLite date strings and numeric seconds/milliseconds, including local file URIs
        // with escaped drives. Bind the same time window used by the caller.
        static string Epoch(string field)=>$"""
            CASE WHEN typeof({field}) in ('integer','real') OR
              (typeof({field})='text' AND length({field}) IN (10,13) AND {field} NOT GLOB '*[^0-9]*') THEN
              CASE WHEN cast({field} as real)>=100000000000 THEN {field}/1000.0 ELSE cast({field} as real) END
              ELSE round((julianday({field})-2440587.5)*86400,3) END
            """;
        var sql=$"""
          SELECT workspace_uris,conversation_id,status,not_fully_idle,killed,step_count,last_user_input_step_index,
          {Epoch("last_user_input_time")},{Epoch("last_modified_time")} AS modified,substr(title,1,120)
          FROM conversation_summaries WHERE coalesce(nesting_depth,0)=0 AND coalesce(parent_conversation_id,'')=''
          AND typeof(last_user_input_step_index)='integer' AND last_user_input_step_index>=-1
          AND modified>=?1 ORDER BY modified DESC LIMIT 1024
          """;
        var rows=new List<Job>();
        IntPtr db=0,st=0;
        try {
            if(sqlite3_open_v2(file,out db,1,0)!=0)throw new IOException();
            sqlite3_busy_timeout(db,220);
            if(sqlite3_prepare_v2(db,sql,-1,out st,0)!=0||sqlite3_bind_double(st,1,now-86400)!=0)throw new InvalidDataException();
            string Text(int i)=>Marshal.PtrToStringUTF8(sqlite3_column_text(st,i))??"";
            double Num(int i)=>sqlite3_column_double(st,i);
            int result;
            while((result=sqlite3_step(st))==100) {
                stats.Candidates++;
                string[]? roots;
                try {roots=JsonSerializer.Deserialize<string[]>(Text(0));} catch(JsonException){stats.Invalid++;continue;}
                var start=Num(7);var time=Num(8);
                if(roots==null||roots.Length==0||!Guid.TryParse(Text(1),out var id)||id==Guid.Empty||start<=0||start>time+1||time>now+60){stats.Invalid++;continue;}
                if(!roots.All(p=>Projects.Matches(p,folder,children))){stats.Reject(time);continue;}
                var project=roots.Length==1?Projects.Normalize(roots[0]):folder;
                stats.Accept(time);
                time=Math.Max(time,start);
                // 首轮可能一直是 -1。按 0 归一，保留有效时间、至少两步和后台状态检查。
                var input=Math.Max(0,(int)Num(6));
                var phase=Num(4)!=0?"stopped":Text(2) switch {
                    "CASCADE_RUN_STATUS_IDLE" when Num(3)!=0=>"running",
                    "CASCADE_RUN_STATUS_IDLE" when Num(5)>input+1=>"done",
                    "CASCADE_RUN_STATUS_RUNNING" or "CASCADE_RUN_STATUS_PENDING"=>"running",
                    "CASCADE_RUN_STATUS_WAITING" or "CASCADE_RUN_STATUS_WAITING_FOR_USER"=>"waiting",
                    "CASCADE_RUN_STATUS_FAILED" or "CASCADE_RUN_STATUS_ERROR"=>"failed",
                    "CASCADE_RUN_STATUS_CANCELED" or "CASCADE_RUN_STATUS_CANCELLED"=>"stopped",_=>""};
                if(phase==""){stats.Invalid++;continue;}
                if(phase is not ("running" or "waiting")&&time<since)continue;
                rows.Add(new Job($"agi-{(long)(start*1000)}-{input}-{id:N}","Antigravity",Job.Safe(Text(9),"AI 会话"),phase,start,time,Turn:true,ConversationId:id.ToString("D")){Project=project});
            }
            if(result==5||result==6)throw new IOException();
            if(result!=101)throw new InvalidDataException();
        } finally {if(st!=0)sqlite3_finalize(st); if(db!=0)sqlite3_close(db);}
        return rows;
    }

    public sealed record DshEntry(long Size,long Modified,string Folder,Job? Row);
    public static List<Job> Dsh(string dir,string folder,double now,double since,Dictionary<string,DshEntry>? cache=null,bool children=false,ScanStats? stats=null) {
        stats??=new();
        string scopeKey=folder+(children?"/*":"");
        var jobs=new List<Job>();
        if(File.GetAttributes(dir).HasFlag(FileAttributes.ReparsePoint))throw new InvalidDataException();
        var keep=new HashSet<string>();
        foreach(var file in new DirectoryInfo(dir).EnumerateFiles("session-*.json")) {
            try {
                if(file.Attributes.HasFlag(FileAttributes.ReparsePoint)||file.Length>8388608||
                   !Guid.TryParse(Path.GetFileNameWithoutExtension(file.Name)[8..],out var id))continue;
                var time=new DateTimeOffset(file.LastWriteTimeUtc).ToUnixTimeMilliseconds()/1000d;
                if(time<now-86400||time>now+60)continue;
                stats.Candidates++;
                keep.Add(file.FullName);
                if(cache!=null && cache.TryGetValue(file.FullName,out var seen)&&seen.Size==file.Length && seen.Modified==file.LastWriteTimeUtc.Ticks && seen.Folder==scopeKey) {
                    if(seen.Row==null)stats.Reject(time);else stats.Accept(time);
                    if(seen.Row is Job old && (old.Phase=="running"||old.Updated>=since))jobs.Add(old);
                    continue;
                }
                using var stream=new FileStream(file.FullName,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete);
                using var doc=JsonDocument.Parse(stream);
                var record=doc.RootElement.GetProperty("record");
                var project=Projects.Normalize(record.GetProperty("identity").GetProperty("cwd").GetString());
                if(!Projects.Matches(project,folder,children)) {
                    stats.Reject(time);
                    if(cache!=null)cache[file.FullName]=new(file.Length,file.LastWriteTimeUtc.Ticks,scopeKey,null);
                    continue;
                }
                stats.Accept(time);
                var rows=record.GetProperty("rows");
                JsonElement Value(string key)=>rows.TryGetProperty(key,out var e)?e.GetProperty("val"):default;
                var meta=Value("sessionListMetadata"); var turn=Value("turnBoundary");
                if(meta.GetProperty("blank").GetBoolean())continue;
                var agent=Value("subagent");
                if(agent.ValueKind==JsonValueKind.Object&&agent.TryGetProperty("parentSessionId",out var parent)&&parent.ValueKind==JsonValueKind.String)continue;
                var stamp=meta.GetProperty("lastPromptAt").GetInt64();
                var start=stamp/1000d;
                if(start<=0||start>time+1)continue;
                var approval=Value("approvalState");
                var active=(turn.TryGetProperty("openTurnStartSeq",out var o)&&o.ValueKind==JsonValueKind.Number)||
                    (approval.ValueKind==JsonValueKind.Object&&approval.TryGetProperty("turnOpen",out var flag)&&flag.ValueKind==JsonValueKind.True);
                var phase=active?"running":turn.GetProperty("lastStepBoundary").GetProperty("kind").GetString() switch{
                    "end"=>"done","abort" or "cancel"=>"stopped","failed" or "error"=>"failed",_=>""};
                if(phase==""||(!active&&(time<since||turn.GetProperty("lastTurn").GetInt32()<=0)))continue;
                var title=Value("title");
                string? model=null;
                var selection=Value("modelSelection");
                if(selection.ValueKind==JsonValueKind.Object&&selection.TryGetProperty("lastUsed",out var last)&&last.ValueKind==JsonValueKind.Object&&
                   last.TryGetProperty("model",out var code)&&code.ValueKind==JsonValueKind.String)model=Job.Safe(code.GetString(),"");
                var job=new Job($"dsh-{stamp}-{id:N}","DeepSeek Harness",Job.Safe(title.ValueKind==JsonValueKind.String?title.GetString():null,"AI 会话"),phase,start,Math.Max(time,start),Turn:true,ConversationId:id.ToString("D"),Model:model){Project=project};
                jobs.Add(job);
                if(cache!=null)cache[file.FullName]=new(file.Length,file.LastWriteTimeUtc.Ticks,scopeKey,job);
            } catch(Exception e) when(e is IOException or UnauthorizedAccessException or JsonException or KeyNotFoundException or InvalidOperationException or FormatException or ArgumentException) {stats.Invalid++;}
        }
        if(cache!=null)foreach(var path in cache.Keys.Where(x=>!keep.Contains(x)).ToArray())cache.Remove(path);
        return jobs;
    }
}
