using System;
using System.Buffers;
using System.Collections.Generic;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace TaskIsland;

// Only the desktop thread index and its local event logs are consulted. No project
// contents, prompts, responses or tool arguments are needed to identify a turn.
public sealed partial class CodexReader {
    const int Chunk = 256 * 1024, MaxLogs = 64;
    const long MaxTail = 64L * 1024 * 1024;
    static readonly StringComparison PathCase = OperatingSystem.IsWindows() ? StringComparison.OrdinalIgnoreCase : StringComparison.Ordinal;
    sealed record ThreadInfo(Guid Id,string File,string Name,Guid? Seen,string? Model,string Folder,Guid? Parent,string Provider,long? Expected,string? Account);
    sealed record Question(string Call,double At,bool Async);
    sealed class State {
        public long Length, Offset;
        public DateTime Modified, Created;
        public Guid Turn;
        public double Start, End;
        public string? Result;
        public Question? Waiting;
        public State Copy() => (State)MemberwiseClone();
    }
    readonly Dictionary<string,State> cache = new();
    public bool Partial {get; private set;}
    public bool HasReceipts {get; private set;}
    public void Reset() {cache.Clear(); Partial=HasReceipts=false;}

    public List<Job> Read(string home,string folder,bool includeChildren,double now,double since,bool orca=false) {
        Partial=HasReceipts=false;
        var root=LocalPath(folder);
        var user=LocalPath(home);
        if(root==null || user==null || root.Equals(user,PathCase) || Path.GetPathRoot(root)==root ||
           !Directory.Exists(root) || IsLink(root))
            throw new InvalidDataException("请选择项目目录");
        var codex=Path.Combine(user,".codex");
        var db=Path.Combine(codex,"state_5.sqlite");
        var sessions=Path.Combine(codex,"sessions");
        if(!Directory.Exists(codex) || IsLink(codex) || !File.Exists(db) || IsLink(db) ||
           !Directory.Exists(sessions) || IsLink(sessions))
            throw new FileNotFoundException("Codex 本地会话不可读");
        var threads=Index(db,root,includeChildren,now,orca:orca);
        var mapping=orca?OrcaMap(Path.Combine(user,"AppData","Roaming","orca","agent-session-domain.db"),threads.ConvertAll(t=>t.Id)):new();
        var jobs=new List<Job>();
        var next=new Dictionary<string,State>();
        foreach(var thread in threads) {
            try {
                var path=LocalPath(thread.File);
                if(path==null || !IsChild(path,sessions) ||
                   !Path.GetFileName(path).StartsWith("rollout-",StringComparison.Ordinal) ||
                   !path.EndsWith($"-{thread.Id:D}.jsonl",StringComparison.OrdinalIgnoreCase)) {
                    Partial=true; continue;
                }
                var state=ReadLog(path);
                next[path]=state;
                if(state.Turn==Guid.Empty || state.Start<=0 || state.Start>now+5) continue;
                var phase=state.Result ?? (state.Waiting==null ? "running" : "waiting");
                var at=state.Result!=null ? state.End : state.Waiting?.At ?? state.Start;
                if(at>now+5 || at<now-86400 || (state.Result!=null && at<since)) continue;
                mapping.TryGetValue(thread.Id,out var session);
                jobs.Add(new Job("codex-turn-"+state.Turn.ToString("D"),orca?"Orca":"Codex",
                    Job.Safe(session?.Title??thread.Name,orca?"Orca 对话":"Codex 对话"),phase,state.Start,at,Turn:true,
                    ConversationId:thread.Id.ToString("D"),ReadAtSource:state.Result!=null && state.Turn==thread.Seen,
                    Model:thread.Model){Project=thread.Folder,OrcaSession=session?.Id});
            } catch(Exception e) when(e is IOException or UnauthorizedAccessException or ArgumentException) {
                Partial=true;
            }
        }
        cache.Clear();
        foreach(var (path,item) in next) cache[path]=item;
        if(Partial && next.Count==0)throw new InvalidDataException("Codex 任务日志不可读");
        return jobs;
    }

    static bool IsLink(string path) => (File.GetAttributes(path)&FileAttributes.ReparsePoint)!=0;
    static string? LocalPath(string path) {
        // Codex for Windows may store extended drive paths. Exclude network,
        // device, stream and traversing paths before making filesystem calls.
        if(OperatingSystem.IsWindows()) {
            path=path.Replace('/','\\');
            if(path.StartsWith(@"\\?\",StringComparison.Ordinal))path=path[4..];
            if(path.Length<3 || !char.IsAsciiLetter(path[0]) || path[1]!=':' || path[2]!='\\' || path.AsSpan(2).Contains(':'))return null;
        }
        if(!Path.IsPathFullyQualified(path) || path.Contains('\0'))return null;
        path=Path.TrimEndingDirectorySeparator(path);
        var normal=Path.GetFullPath(path);
        return path.Equals(normal,PathCase) ? normal : null;
    }
    static bool IsChild(string path,string root) {
        var prefix=root+Path.DirectorySeparatorChar;
        if(!path.StartsWith(prefix,PathCase))return false;
        foreach(var part in path[prefix.Length..].Split(Path.DirectorySeparatorChar)) {
            if(part.Length==0 || part.StartsWith('.') || (OperatingSystem.IsWindows() && (part.EndsWith('.') || part.EndsWith(' '))))return false;
            root=Path.Combine(root,part);
            var attr=File.GetAttributes(root);
            if((attr&(FileAttributes.ReparsePoint|FileAttributes.Hidden))!=0)return false;
        }
        return true;
    }
    static string? DisplayModel(string name) {
        name=name.Trim();
        return name.Length is >=2 and <=48 && Regex.IsMatch(name,@"^[\p{L}0-9][\p{L}0-9_. +()-]*$") &&
            !Regex.IsMatch(name,@"(?i)token|secret|password|cookie|key|sk-|密码|密钥|令牌|[a-z0-9]{20,}") ? name : null;
    }

    // Use Windows' built-in SQLite in read-only mode. Release the read transaction
    // before opening any JSONL files. Only optional columns may be missing.
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_open_v2([MarshalAs(UnmanagedType.LPUTF8Str)]string path,out IntPtr db,int flags,IntPtr vfs);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_busy_timeout(IntPtr db,int ms);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_prepare_v2(IntPtr db,[MarshalAs(UnmanagedType.LPUTF8Str)]string sql,int size,out IntPtr stmt,IntPtr tail);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_double(IntPtr stmt,int i,double value);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_bind_text(IntPtr stmt,int i,[MarshalAs(UnmanagedType.LPUTF8Str)]string value,int size,IntPtr release);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern IntPtr sqlite3_column_text(IntPtr stmt,int i);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_step(IntPtr stmt);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_finalize(IntPtr stmt);
    [DllImport("winsqlite3",CallingConvention=CallingConvention.Cdecl)] static extern int sqlite3_close(IntPtr db);

    List<ThreadInfo> Index(string file,string folder,bool children,double now,bool metering=false,UsagePartition? automatic=null,bool orca=false) {
        IntPtr db=0,stmt=0;
        var rows=new List<ThreadInfo>();
        bool Supports(string query) {
            var result=sqlite3_prepare_v2(db,query,-1,out var test,0);
            if(test!=0)sqlite3_finalize(test);
            return result==0;
        }
        string Text(int i)=>Marshal.PtrToStringUTF8(sqlite3_column_text(stmt,i))??"";
        try {
            if(sqlite3_open_v2(file,out db,1,0)!=0)throw new InvalidDataException();
            sqlite3_busy_timeout(db,80);
            HasReceipts=!orca && Supports("SELECT thread_id,last_published_turn,first_unread_turn FROM thread_read_receipts LIMIT 0");
            var read=HasReceipts ? "CASE WHEN r.first_unread_turn IS NULL THEN r.last_published_turn END" : "NULL";
            var join=HasReceipts ? "LEFT JOIN thread_read_receipts r ON t.id=r.thread_id" : "";
            var model=Supports("SELECT model FROM threads LIMIT 0") ? "CASE WHEN length(t.model)<=48 THEN t.model END" : "NULL";
            var name=Supports("SELECT name FROM threads LIMIT 0") ? "substr(t.name,1,120)" : "''";
            if(!metering && Supports("SELECT title FROM threads LIMIT 0"))name=$"coalesce(nullif({name},''),substr(t.title,1,120))";
            var cwd=OperatingSystem.IsWindows() ? @"rtrim(replace(replace(t.cwd,'\\?\',''),'\','/'),'/')" : "rtrim(t.cwd,'/')";
            var subtree=children ? $" OR substr({cwd},1,length(?2)+1)=(?2||'/') COLLATE NOCASE" : "";
            bool edges=metering && Supports("SELECT parent_thread_id,child_thread_id FROM thread_spawn_edges LIMIT 0");
            if(edges)join+=" LEFT JOIN (SELECT child_thread_id,min(parent_thread_id) AS parent FROM thread_spawn_edges GROUP BY child_thread_id HAVING count(DISTINCT parent_thread_id)=1) edge ON edge.child_thread_id=t.id";
            string parent=edges?"edge.parent":"NULL";
            var sourceFilter=metering ? "t.originator IN ('Codex Desktop','orca_desktop','codex_cli_rs','codex_vscode')" : "t.archived=0 AND t.originator='Codex Desktop'";
            if(orca)sourceFilter="t.archived=0 AND t.originator='orca_desktop'";
            sourceFilter="("+sourceFilter+" AND t.thread_source='user')";
            if(edges)sourceFilter=$"({sourceFilter} OR {parent} IS NOT NULL)";
            var cap=metering ? -1:MaxLogs;
            var scope=automatic.HasValue
                ? $"{cwd}<>?2 COLLATE NOCASE AND ({MeterPartitionSql(automatic.Value)})"
                : $"{cwd}=?2 COLLATE NOCASE{subtree}";
            var validDirs=new Dictionary<string,bool>(StringComparer.OrdinalIgnoreCase);
            var account=metering&&Supports("SELECT creator_account_id FROM threads LIMIT 0")?"t.creator_account_id":"NULL";
            var counter=metering&&Supports("SELECT tokens_used FROM threads LIMIT 0")?"t.tokens_used":"NULL";
            var sql=$"""
                SELECT t.id,t.rollout_path,{name},{read},{model},t.cwd,{parent},t.originator,{counter},{account}
                  FROM threads t {join}
                 WHERE {sourceFilter}
                   AND t.updated_at>=?1 AND ({scope})
                 ORDER BY t.updated_at DESC LIMIT {(cap<0?-1:cap+1)}
                """;
            if(sqlite3_prepare_v2(db,sql,-1,out stmt,0)!=0 ||
               sqlite3_bind_double(stmt,1,metering ? 0:now-86400)!=0 ||
               sqlite3_bind_text(stmt,2,folder.Replace(Path.DirectorySeparatorChar,'/'),-1,new IntPtr(-1))!=0)
                throw new InvalidDataException("不支持当前 Codex 会话索引");
            int rc;
            while((rc=sqlite3_step(stmt))==100) {
                if(rows.Count==cap){Partial=true;break;}
                try {
                    if(!Guid.TryParse(Text(0),out var id))continue;
                    var dir=LocalPath(Text(5));
                    if(dir==null)continue;
                    if(automatic.HasValue) {
                        if(!validDirs.TryGetValue(dir,out bool ok))
                            validDirs[dir]=ok=MeterDirectory(dir,folder);
                        if(!ok)continue;
                    } else if(!dir.Equals(folder,PathCase) && !(children && IsChild(dir,folder)))continue;
                    rows.Add(new(id,Text(1),Text(2),Guid.TryParse(Text(3),out var seen)?seen:null,DisplayModel(Text(4)),dir,Guid.TryParse(Text(6),out var pid)?pid:null,Text(7)=="orca_desktop"?"Orca":"Codex",long.TryParse(Text(8),out var expected)?expected:null,Text(9)));
                } catch(Exception e) when(e is IOException or UnauthorizedAccessException or ArgumentException) {continue;}
            }
            if(rc!=101 && rc!=100)throw new InvalidDataException();
        } finally {
            if(stmt!=0)sqlite3_finalize(stmt);
            if(db!=0)sqlite3_close(db);
        }
        return rows;
    }

    // On a cold read, locate the last started turn in bounded chunks. A split
    // envelope is covered by the overlap. Never skip an unfinished last line.
    static long ReplayStart(FileStream file,long floor,long size,byte[] block) {
        if(size-floor<=Chunk)return floor;
        ReadOnlySpan<byte> marker="\"type\":\"task_started\""u8;
        for(long end=size;end>floor;end-=Chunk) {
            var start=Math.Max(floor,end-Chunk);
            var bytes=block.AsSpan(0,(int)(Math.Min(size,end+1024)-start));
            file.Position=start;
            file.ReadExactly(bytes);
            int limit=bytes.Length,index;
            while((index=bytes[..limit].LastIndexOf(marker))>=0) {
                limit=index;
                var pos=bytes[..index].LastIndexOf((byte)'\n')+1;
                if((pos==0 && start!=0) || index-pos>256)continue;
                var line=bytes[pos..];
                if(line.StartsWith("{\"timestamp\":"u8) && line[..(index-pos)].IndexOf("\"type\":\"event_msg\""u8)>=0)
                    return start+pos;
            }
        }
        return floor;
    }

    State ReadLog(string path) {
        var info=new FileInfo(path);
        var size=info.Length;
        cache.TryGetValue(path,out var old);
        if(old?.Length==size && old.Modified==info.LastWriteTimeUtc && old.Created==info.CreationTimeUtc)return old;
        var floor=Math.Max(0,size-MaxTail);
        var state=old!=null && old.Created==info.CreationTimeUtc && old.Length<size && old.Offset>=floor ? old.Copy() : new State();
        state.Length=size;state.Modified=info.LastWriteTimeUtc;state.Created=info.CreationTimeUtc;
        using var file=new FileStream(path,FileMode.Open,FileAccess.Read,FileShare.ReadWrite|FileShare.Delete);
        var rented=ArrayPool<byte>.Shared.Rent(Chunk+1024);
        try {
            long offset=state.Offset>0 ? state.Offset : ReplayStart(file,floor,size,rented);
            bool skip=offset>0 && offset==floor && state.Offset==0;
            file.Position=offset;
            Span<byte> joined=stackalloc byte[3072];
            int count=0;
            while(offset<size) {
                var block=rented.AsSpan(0,(int)Math.Min(Chunk,size-offset));
                file.ReadExactly(block);
                while(!block.IsEmpty) {
                    var nl=block.IndexOf((byte)'\n');
                    var part=nl<0 ? block : block[..nl];
                    if(!skip) {
                        // Keep only a short header and tail, including for multi-MB outputs.
                        if(count+part.Length<=joined.Length) {
                            part.CopyTo(joined[count..]);count+=part.Length;
                        } else {
                            if(count<1024)part[..(1024-count)].CopyTo(joined[count..]);
                            int tail=Math.Min(part.Length,2048);
                            if(tail<2048)joined.Slice(count-(2048-tail),2048-tail).CopyTo(joined[1024..]);
                            part[^tail..].CopyTo(joined[(3072-tail)..]);
                            count=3072;
                        }
                        if(nl>=0)Consume(joined[..count],state);
                    }
                    int n=part.Length+(nl>=0 ? 1 : 0);
                    offset+=n;block=block[n..];
                    if(nl>=0){skip=false;count=0;state.Offset=offset;}
                }
            }
        } finally {ArrayPool<byte>.Shared.Return(rented,clearArray:true);}
        return state;
    }

    static string? CallId(ReadOnlySpan<byte> line) {
        ReadOnlySpan<byte> marker="\"call_id\":\""u8;
        int id=line.LastIndexOf(marker);
        if(id<0)return null;
        var tail=line[(id+marker.Length)..];
        int end=tail.IndexOf((byte)'"');
        if(end is <8 or >101 || !tail.StartsWith("call_"u8))return null;
        var call=Encoding.ASCII.GetString(tail[..end]);
        return Regex.IsMatch(call,@"^call_[a-zA-Z0-9_-]+$") ? call : null;
    }

    // Inspect just the envelope. Async tool acceptance isn't the user's answer.
    static void Consume(ReadOnlySpan<byte> line,State state) {
        if(!line.StartsWith("{\"timestamp\":"u8))return;
        var head=line[..Math.Min(1024,line.Length)];
        try {
            var r=new Utf8JsonReader(head,false,default);
            double time=0;
            bool events=false, response=false;
            if(!r.Read() || r.TokenType!=JsonTokenType.StartObject)return;
            while(r.Read() && r.TokenType==JsonTokenType.PropertyName) {
                if(r.ValueTextEquals("timestamp"u8)) {
                    if(!r.Read() || r.TokenType!=JsonTokenType.String || !r.TryGetDateTimeOffset(out var date))return;
                    time=date.ToUnixTimeMilliseconds()/1000d;
                } else if(r.ValueTextEquals("type"u8)) {
                    if(!r.Read() || r.TokenType!=JsonTokenType.String)return;
                    events=r.ValueTextEquals("event_msg"u8);
                    response=r.ValueTextEquals("response_item"u8);
                } else if(r.ValueTextEquals("payload"u8)) {
                    if(time<=0 || !r.Read() || r.TokenType!=JsonTokenType.StartObject ||
                       !r.Read() || r.TokenType!=JsonTokenType.PropertyName || !r.ValueTextEquals("type"u8) ||
                       !r.Read() || r.TokenType!=JsonTokenType.String)return;
                    if(events) {
                        var phase=r.ValueTextEquals("task_started"u8)?"running":
                                  r.ValueTextEquals("task_complete"u8)?"done":
                                  r.ValueTextEquals("turn_aborted"u8)?"stopped":null;
                        if(phase==null)return;
                        while(r.Read() && r.TokenType==JsonTokenType.PropertyName) {
                            if(r.ValueTextEquals("turn_id"u8)) {
                                if(!r.Read() || r.TokenType!=JsonTokenType.String || !r.TryGetGuid(out var turn))return;
                                if(phase=="running") {
                                    state.Turn=turn;state.Start=time;
                                    state.Result=null;state.Waiting=null;state.End=0;
                                } else if(state.Turn==turn && time>=state.Start) {
                                    state.Result=phase;state.End=time;state.Waiting=null;
                                }
                                return;
                            }
                            if(!r.TrySkip())return;
                        }
                    } else if(response && state.Turn!=Guid.Empty && state.Result==null && time>=state.Start) {
                        if(r.ValueTextEquals("function_call"u8)) {
                            bool async=head.IndexOf("\"name\":\"request_user_input_async\""u8)>=0;
                            if((async || head.IndexOf("\"name\":\"request_user_input\""u8)>=0) && CallId(line) is {} call)
                                state.Waiting=new(call,time,async);
                        } else if(state.Waiting is {} pending && time>=pending.At) {
                            if(!pending.Async) {
                                if(r.ValueTextEquals("function_call_output"u8) && CallId(head)==pending.Call)state.Waiting=null;
                            } else if(r.ValueTextEquals("message"u8) && head.IndexOf("\"role\":\"user\""u8)>=0) {
                                ReadOnlySpan<byte> marker="""<send_user_message_question_reply>\n[{\"questionItemId\":\"[\\\"request_user_input_async\\\",\\\"call_"""u8;
                                int at=head.IndexOf(marker);
                                if(at>=0 && head[(at+marker.Length)..].StartsWith(Encoding.ASCII.GetBytes(pending.Call[5..]+"\\")))
                                    state.Waiting=null;
                            }
                        }
                    }
                    return;
                } else if(!r.TrySkip())return;
            }
        } catch(JsonException) { /* Damaged unrelated lines do not end a task. */ }
    }
}
