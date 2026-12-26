using System;
using TaskIsland;

public static class JumpChecks {
    static void Check(bool valid,string name) {
        if(!valid)throw new InvalidOperationException("Jump policy: "+name);
    }
    public static void Verify() {
        var guid=Guid.NewGuid();
        var other=Guid.NewGuid();
        const string title="校对报价表";
        var codex=new Job("codex-test","Codex",title,"done",10,30,Turn:true,ConversationId:guid.ToString("D"));
        var antigravity=codex with {App="Antigravity",Id=$"agi-1000-4-{guid:N}",ConversationId=null};
        var dsh=codex with {App="DeepSeek Harness",Id=$"dsh-1000-{guid:N}",ConversationId=null};
        foreach(var job in new[]{codex,antigravity,dsh}) {
            Check(JumpPolicy.Identifier(job)==guid,"expected conversation ID");
            Check(JumpPolicy.Rank(job,$"thread-{guid:N}","其他标题",false)==2,"identity outranks stale title");
            Check(JumpPolicy.Rank(job,$"session-{guid:D}".ToUpperInvariant(),null,false)==2,"hyphenated ID");
            Check(JumpPolicy.Rank(job,$"thread-{other:D}",title,true)==0,"conflicting ID");
            Check(JumpPolicy.Rank(job,$"{other:D}/{guid:N}",title,true)==0,"multiple IDs");
            Check(JumpPolicy.Rank(job,"f"+guid.ToString("N"),"其他标题",true)==0,"no UUID substring match");
            Check(JumpPolicy.Rank(job,"",title,false)==0,"duplicate task title");
            Check(JumpPolicy.Rank(job,"",title+"副本",true)==0,"no partial match");
            Check(JumpPolicy.Rank(job,null,"  "+title+"  ",true)==1,"exact unique title");
        }
        Check(JumpPolicy.Rank(dsh,null,title+" 18分钟前",true)==1,"DSH relative time");
        Check(JumpPolicy.Rank(dsh,null,title+" 11:07",true)==1,"DSH time");
        Check(JumpPolicy.Rank(dsh,null,title+" 25:45",true)==0,"invalid clock");
        Check(JumpPolicy.Rank(codex,null,title+" 刚刚",true)==0,"no lossy Codex suffix removal");
        Check(!JumpPolicy.Supports(codex with {App="Unknown"}),"unsupported source");
        Check(!JumpPolicy.Supports(codex with {Turn=false}),"window-only activity");
        foreach(var label in new[]{"继续","批准","Approve","AI 会话","Codex 对话","AI 对话 1","#1234","新对话","长标题…",new string('A',40)}) {
            Check(JumpPolicy.Rank(codex with {Title=label},null,label,true)==0,"ambiguous or truncated title");
        }
        Check(JumpPolicy.UniqueBest(Array.Empty<int>())<0,"empty");
        Check(JumpPolicy.UniqueBest(new[]{0,0})<0,"unrelated");
        Check(JumpPolicy.UniqueBest(new[]{1,1})<0,"duplicate titles");
        Check(JumpPolicy.UniqueBest(new[]{1,1,2,1})==2,"one exact ID");
        Check(JumpPolicy.UniqueBest(new[]{2,1,2})<0,"ID appears in two windows");
        Check(JumpPolicy.Scope("会话列表")==1 && JumpPolicy.Scope("Thread List")==1 &&
              JumpPolicy.Scope("project_sidebar")==1,"navigation hints");
        Check(JumpPolicy.Scope("Chat Messages")==-1 && JumpPolicy.Scope("composer")==-1 &&
              JumpPolicy.Scope("approval-list")==-1 && JumpPolicy.Scope("未知控件")==0,"non-navigation hints");
        Console.WriteLine("PASS Windows jump policy · Codex, Antigravity and DSH IDs, ambiguous titles, time suffixes, sidebar filters (synthetic only)");
    }
}
