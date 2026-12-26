using System;
using System.Collections.Generic;
using System.Linq;
using System.Text.RegularExpressions;

namespace TaskIsland;

// Only Exact is evidence that the user reached the requested conversation.
public enum JumpResult { Exact, WindowOnly, Failed, NoWindow, ForegroundDenied, Ambiguous, Unverified, TimedOut, LinkSent }

internal static class JumpPolicy {
    static readonly Regex IdPattern=new(
        @"(?<![a-f0-9])(?:[a-f0-9]{8}(?:-[a-f0-9]{4}){3}-[a-f0-9]{12}|[a-f0-9]{32})(?![a-f0-9])",
        RegexOptions.IgnoreCase|RegexOptions.CultureInvariant);
    static readonly Regex RelativeTime=new(
        @"\s+(?:刚刚|昨天|前天|[0-9]{1,3}(?:秒|分钟|小时|天|周|个月)前?|[0-9]{1,3}[smhdw]|(?:[01]?\d|2[0-3]):[0-5]\d)$");
    static readonly HashSet<string> Ambiguous=new(StringComparer.OrdinalIgnoreCase) {
        "Orca","Orca 对话","AI 会话","AI 对话","Codex 对话","Codex","Antigravity","DeepSeek Harness","主聊天","新对话","新建对话","新聊天",
        "取消","删除","批准","继续","确认","发送","停止","同意","允许","拒绝","审批","接受","重试",
        "New chat","New thread","Untitled","Cancel","Delete","Approve","Continue","Confirm","Send","Stop",
        "Accept","Allow","Deny","Reject","Retry"
    };

    public static bool Supports(Job row)=>row.Turn && row.App is "Codex" or "Orca" or "Antigravity" or "DeepSeek Harness";
    public static bool Acknowledges(Job clicked,Job current,JumpResult result)=>
        result==JumpResult.Exact && (clicked.Result||clicked.Phase=="waiting") &&
        clicked.App==current.App && clicked.Project==current.Project && clicked.ConversationId==current.ConversationId &&
        clicked.EventKey==current.EventKey;

    internal static bool RouteMatches(Source source,string owner,IEnumerable<string> windows,IEnumerable<string> running){
        var comparison=StringComparer.OrdinalIgnoreCase;
        if(!source.Enabled||!System.IO.Path.IsPathFullyQualified(owner)||Supported.Product(owner)!=source.Name||
           (System.IO.Path.IsPathFullyQualified(source.Path)&&!comparison.Equals(source.Path,owner)))return false;
        var clients=windows.Distinct(comparison).ToArray();
        var files=running.Distinct(comparison).ToArray();
        return files.Contains(owner,comparison) && (clients.Length==0
            ? files.Length==1 : clients.Length==1 && comparison.Equals(clients[0],owner));
    }

    public static string? Link(Job row,bool needWindow){
        if(!Supports(row)||Identifier(row) is not Guid id)return null;
        if(row.App=="Codex")return "codex://threads/"+id.ToString("D");
        if(row.App=="DeepSeek Harness"&&needWindow)return "dsh://open";
        return null;
    }
    public static bool LinkItem(string id,Job row) {
        if(Identifier(row) is not Guid wanted||id.Length>100)return false;
        var match=Regex.Match(id,@"^(?:thread|conversation|session|chat)(?:[-_:/](?:item|link|row))?[-_:/]([a-f0-9-]{32,36})$",RegexOptions.IgnoreCase);
        return match.Success&&Guid.TryParse(match.Groups[1].Value,out var got)&&(got==wanted||row.App=="Orca"&&got==row.OrcaSession);
    }
    public static string ResultLabel(JumpResult result)=>result switch{
        JumpResult.Exact=>"已定位原会话",JumpResult.NoWindow=>"未找到窗口 · 请打开客户端",
        JumpResult.WindowOnly=>"仅恢复窗口 · 请展开会话列表",JumpResult.Ambiguous=>"多个匹配项 · 未选择",
        JumpResult.ForegroundDenied=>"未能置前 · 请切到客户端",JumpResult.Unverified=>"未确认选中 · 保留未读",
        JumpResult.TimedOut=>"定位超时 · 保留未读",JumpResult.LinkSent=>"已请求打开 · 选中待确认",
        _=>"未定位 · 请核对来源"};
    // Old DSH and Antigravity parsers ended IDs with a 32-digit conversation UUID.
    public static Guid? Identifier(Job row) {
        var id=row.ConversationId;
        if(string.IsNullOrEmpty(id) && (
            (row.App=="Antigravity" && row.Id.StartsWith("agi-",StringComparison.Ordinal)) ||
            (row.App=="DeepSeek Harness" && row.Id.StartsWith("dsh-",StringComparison.Ordinal)))) {
            id=row.Id[(row.Id.LastIndexOf('-')+1)..];
        }
        return (Guid.TryParseExact(id,"N",out var g)||Guid.TryParseExact(id,"D",out g)) && g!=Guid.Empty ? g : null;
    }

    // A known conflicting identity always invalidates a name match. Never match a truncated prefix.
    public static int Rank(Job row,string? automationId,string? label,bool allowTitle) {
        if(!Supports(row) || automationId?.Length>512)return 0;
        var ids=IdPattern.Matches(automationId??"");
        if(ids.Count!=0) {
            return ids.Count==1 && Identifier(row) is Guid wanted &&
                   Guid.TryParse(ids[0].Value,out var id) && (id==wanted||row.App=="Orca"&&id==row.OrcaSession) ? 2 : 0;
        }
        if(!allowTitle || string.IsNullOrEmpty(label) || label.Length>160)return 0;
        var title=row.DisplayName.Trim();
        if(title.Length is <2 or >=40 || title.StartsWith('#') || title.StartsWith("对话 · ",StringComparison.Ordinal)
            || title.StartsWith("AI 对话 ",StringComparison.Ordinal)
            || title.EndsWith('…') || title.EndsWith("...",StringComparison.Ordinal) || Ambiguous.Contains(title))return 0;
        var value=label.Trim();
        if(value==title)return 1;
        return row.App=="DeepSeek Harness" && RelativeTime.Replace(value,"")==title ? 1 : 0;
    }

    public static int UniqueBest(IReadOnlyList<int> ranks) {
        var index=-1;
        var best=0;
        for(var i=0;i<ranks.Count;i++) {
            if(ranks[i]>best){index=i;best=ranks[i];}
            else if(ranks[i]==best)index=-1;
        }
        return index;
    }

    static readonly string[] NavigationNames={
        "sidebar","side-bar","history","session-history","sessions-list","recent-sessions","聊天列表","会话历史","navigation","navigationview","conversation-list","thread-list","session-list",
        "chat-list","recent-chats","chat-history","conversations","chats","sessions","threads","侧边栏",
        "会话列表","对话列表","历史对话","聊天记录","最近对话","最近会话","旁聊","会话","对话"
    };
    static readonly string[] OtherNames={
        "messages","message-list","chat-messages","composer","editor","terminal","explorer",
        "approval","confirmation","permission","user-input","ask-user","prompt","permissions",
        "file-list","审批","确认","聊天消息","消息列表","输入区","终端","资源管理器"
    };
    // Scope only comes from the candidate's parent containers, never its own label.
    public static int Scope(string? value) {
        if(string.IsNullOrWhiteSpace(value) || value.Length>90)return 0;
        string key=value.Trim().ToLowerInvariant().Replace(' ','-').Replace('_','-');
        bool Matches(string s)=>key==s || key.StartsWith(s+"-",StringComparison.Ordinal)
                                       || key.EndsWith("-"+s,StringComparison.Ordinal);
        return OtherNames.Any(Matches) ? -1 : NavigationNames.Any(Matches) ? 1 : 0;
    }
}
