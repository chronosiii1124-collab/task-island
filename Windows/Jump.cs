using System;
using System.Collections.Generic;
using System.Diagnostics;
using System.Linq;
using System.Runtime.InteropServices;
using System.Threading;
using System.Windows.Automation;
using WindowInfo=TaskIsland.Desktop.WindowInfo;

namespace TaskIsland;

// Call from a worker thread in response to an explicit click. Never launch a path or URI from a job.
static class Jump {
    [DllImport("user32.dll")] static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr w);
    [DllImport("user32.dll")] static extern bool ShowWindowAsync(IntPtr w,int command);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr w);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr w);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr w,out int pid);
    [DllImport("user32.dll",EntryPoint="GetWindowLongW")] static extern int GetWindowStyle(IntPtr w,int index);
    [DllImport("user32.dll")] static extern IntPtr GetWindow(IntPtr w,uint command);
    [StructLayout(LayoutKind.Sequential)]
    struct Bounds { public int Left,Top,Right,Bottom; }
    [DllImport("user32.dll")] static extern bool GetWindowRect(IntPtr w,out Bounds bounds);
    const int Restore=9, ExStyle=-20, ToolWindow=0x80, NoActivate=0x08000000;
    const uint Owner=4;
    const int SearchBudgetMs=3200;

    static bool Usable(WindowInfo window) {
        var handle=(IntPtr)window.Handle;
        if(!IsWindowVisible(handle) || !IsWindowEnabled(handle) ||
            (GetWindowStyle(handle,ExStyle)&(ToolWindow|NoActivate))!=0)return false;
        if(!IsIconic(handle) && (!GetWindowRect(handle,out var rect) ||
            rect.Right-rect.Left<120 || rect.Bottom-rect.Top<80))return false;
        var owner=GetWindow(handle,Owner);
        return owner==IntPtr.Zero || !IsWindowVisible(owner);
    }

    // HWNDs may be reused. Check process lifetime as well as the configured executable before acting.
    static bool SameInstance(WindowInfo window) {
        if(!Usable(window) || GetWindowThreadProcessId((IntPtr)window.Handle,out int pid)==0)return false;
        using var process=Process.GetProcessById(pid);
        return window.Instance==$"{pid}-{process.StartTime.Ticks}" &&
            string.Equals(process.MainModule?.FileName,window.File,StringComparison.OrdinalIgnoreCase);
    }
    static bool Active(WindowInfo window)=>GetForegroundWindow()==(IntPtr)window.Handle &&
        !IsIconic((IntPtr)window.Handle) && Usable(window);

    static bool BringForward(WindowInfo window,IntPtr previous) {
        if(!SameInstance(window))return false;
        var handle=(IntPtr)window.Handle;
        bool StillRequested() {
            var current=GetForegroundWindow();
            return current==IntPtr.Zero || current==handle || current==previous;
        }
        if(!StillRequested())return false;
        if(IsIconic(handle)) {
            ShowWindowAsync(handle,Restore);
            for(int i=0;i<20 && IsIconic(handle);i++)Thread.Sleep(20);
            if(IsIconic(handle) || !SameInstance(window) || !StillRequested())return false;
        }
        if(!Active(window))SetForegroundWindow(handle);
        for(int i=0;i<12 && !Active(window) && StillRequested();i++)Thread.Sleep(20);
        return Active(window);
    }

    sealed record Match(WindowInfo Window,AutomationElement Element,int Rank);

    // Inspect only navigation items. Editable fields, toolbars, menus and message content
    // must never be used to infer the destination. Generic buttons are not destinations.
    internal static bool NavigationItem(AutomationElement item,WindowInfo window,Job row,int rank) {
        var walker=TreeWalker.ControlViewWalker;
        var node=item;
        bool navigation=false,collection=false,project=false;
        bool link=item.Current.ControlType==ControlType.Button || item.Current.ControlType==ControlType.Hyperlink;
        if(link&&(rank!=2||!JumpPolicy.LinkItem(item.Current.AutomationId??"",row)))return false;
        for(int n=0;n<22;n++) {
            node=walker.GetParent(node);
            if(node==null)return false;
            var parent=node.Current;
            if((IntPtr)parent.NativeWindowHandle==(IntPtr)window.Handle)return rank==2?(navigation||(!link&&collection)):(navigation && project);
            var type=parent.ControlType;
            if(type==ControlType.Window || type==ControlType.Edit || type==ControlType.Button ||
               type==ControlType.Menu || type==ControlType.MenuItem || type==ControlType.ToolBar ||
               type==ControlType.ComboBox || type==ControlType.Hyperlink)return false;
            bool container=type==ControlType.List || type==ControlType.Tree || type==ControlType.Tab ||
                           type==ControlType.DataGrid || type==ControlType.Table;
            collection|=container;
            if(type==ControlType.Tree && row.App=="DeepSeek Harness" && rank==2 && !link)navigation=true;
            if(rank==1&&row.Project!=null&&(Projects.Matches(parent.Name,row.Project,false)||
                Projects.Matches(parent.AutomationId,row.Project,false)))project=true;
            if(!container && type!=ControlType.Pane && type!=ControlType.Group && type!=ControlType.Custom)continue;
            foreach(string hint in new[]{parent.AutomationId,parent.ClassName,parent.Name}) {
                int scope=JumpPolicy.Scope(hint);
                if(scope<0)return false;
                navigation|=scope>0;
            }
        }
        return false;
    }

    static bool ItemType(ControlType type)=>type==ControlType.TreeItem || type==ControlType.ListItem ||
        type==ControlType.TabItem || type==ControlType.DataItem;

    static Match? Find(WindowInfo[] windows,Job row,bool allowTitle,Stopwatch timer,out bool ambiguous,Action<string>? report=null) {
        ambiguous=false;
        var matches=new List<Match>();
        var types=new OrCondition(new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.TreeItem),
            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.ListItem),
            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.TabItem),
            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.DataItem),
            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Hyperlink),
            new PropertyCondition(AutomationElement.ControlTypeProperty,ControlType.Button));
        var cache=new CacheRequest();
        cache.Add(AutomationElement.AutomationIdProperty);
        cache.Add(AutomationElement.NameProperty);
        int count=0,idHits=0,titleHits=0;
        foreach(var window in windows) {
            if(timer.ElapsedMilliseconds>SearchBudgetMs || !SameInstance(window))return null;
            var root=AutomationElement.FromHandle((IntPtr)window.Handle);
            AutomationElementCollection items;
            using(cache.Activate())items=root.FindAll(TreeScope.Descendants,types);
            count+=items.Count;
            if(count>2500){report?.Invoke("控件超出检查上限");return null;}
            foreach(AutomationElement item in items) {
                if(timer.ElapsedMilliseconds>SearchBudgetMs)return null;
                int rank=JumpPolicy.Rank(row,item.Cached.AutomationId,item.Cached.Name,allowTitle);
                if(rank==2)idHits++;
                if(rank==1)titleHits++;
                if(rank>0 && NavigationItem(item,window,row,rank))matches.Add(new(window,item,rank));
            }
        }
        report?.Invoke($"检查 {count} 项 · 标识命中 {idHits} · 标题命中 {titleHits} · 可定位 {matches.Count}");
        int best=JumpPolicy.UniqueBest(matches.Select(m=>m.Rank).ToArray());
        ambiguous=best<0&&matches.Count>0;
        return best<0 ? null : matches[best];
    }

    static bool Select(Match match,Job row,bool allowTitle,Stopwatch timer,CancellationToken stop) {
        var item=match.Element;
        bool Valid() {
            var info=item.Current;
            return !stop.IsCancellationRequested && (ItemType(info.ControlType)||JumpPolicy.LinkItem(info.AutomationId??"",row)) && info.IsEnabled &&
                JumpPolicy.Rank(row,info.AutomationId,info.Name,allowTitle)>=match.Rank && Active(match.Window);
        }
        if(!Valid() || !NavigationItem(item,match.Window,row,match.Rank) || !SameInstance(match.Window))return false;
        if(item.TryGetCurrentPattern(SelectionItemPattern.Pattern,out var raw) && raw is SelectionItemPattern selection){
            if(selection.Current.IsSelected)return Valid();
            if(!Valid() || timer.ElapsedMilliseconds>SearchBudgetMs)return false;
            stop.ThrowIfCancellationRequested();
            selection.Select();
            foreach(int delay in new[]{0,60,110,180}) {
                if(delay>0)Thread.Sleep(delay);
                if(!Active(match.Window))return false;
                if(selection.Current.IsSelected)return Valid()&&NavigationItem(item,match.Window,row,match.Rank);
            }
        } else if(match.Rank==2 && JumpPolicy.LinkItem(item.Current.AutomationId??"",row) &&
            item.TryGetCurrentPattern(InvokePattern.Pattern,out var invoke)&&invoke is InvokePattern action&&
            timer.ElapsedMilliseconds<SearchBudgetMs&&Valid()&&NavigationItem(item,match.Window,row,match.Rank)){
            // Only an explicit navigation ID equal to the full requested UUID. Invocation alone
            // isn't a read receipt. A return to the correct item must be confirmed separately.
            stop.ThrowIfCancellationRequested();
            action.Invoke();
            Thread.Sleep(150);
            var fresh=Find([match.Window],row,false,timer,out _);
            return fresh!=null && Active(match.Window) && fresh.Element.TryGetCurrentPattern(SelectionItemPattern.Pattern,out var checkedItem)
                && checkedItem is SelectionItemPattern selected&&selected.Current.IsSelected;
        }
        return false;
    }

    public static JumpResult Open(Source source,Job row,bool allowTitle,Action<string> stage,CancellationToken stop) {
        WindowInfo? shown=null;
        bool linked=false;
        try {
            if(!source.Enabled || row.App!=source.Name || string.IsNullOrWhiteSpace(source.Path))return JumpResult.Failed;
            var foreground=GetForegroundWindow();
            WindowInfo[] Windows(){
                var all=Desktop.Windows();
                var resolved=Monitor.Resolve(source,all);
                return all.Where(w=>string.Equals(w.File,resolved.Path,StringComparison.OrdinalIgnoreCase)
                    && (row.Window==0 || row.Window==w.Handle) && Usable(w)).ToArray();
            }
            var windows=Windows();
            stage("可用窗口 "+windows.Length);
            if(row.Window==0 && JumpPolicy.Supports(row) && (row.App=="Codex"||windows.Length==0)){
                stop.ThrowIfCancellationRequested();
                linked=ClientApps.Route(source,row,windows.Select(w=>w.File).ToArray(),stage,stop);
                if(linked){
                    stage(row.App=="Codex"?"已派发线程链接":"已请求恢复客户端");
                    foreach(int delay in new[]{120,230,420,600}){
                        stop.ThrowIfCancellationRequested();
                        Thread.Sleep(delay);
                        windows=Windows();
                        if(windows.Any(Active))break;
                    }
                }
            }
            if(windows.Length==0){stage("未找到窗口");return linked?JumpResult.LinkSent:JumpResult.NoWindow;}
            if(windows.Length==1) {
                if(stop.IsCancellationRequested||!BringForward(windows[0],foreground))return JumpResult.ForegroundDenied;
                shown=windows[0];stage("窗口已置前");
            }
            if(JumpPolicy.Supports(row)) {
                var timer=Stopwatch.StartNew();
                foreach(int delay in new[]{0,150,320,520}) {
                    stop.ThrowIfCancellationRequested();
                    if(delay!=0)Thread.Sleep(delay);
                    if(shown!=null && !Active(shown))return JumpResult.ForegroundDenied;
                    string summary="";
                    var match=Find(windows,row,allowTitle && windows.Length==1,timer,out bool ambiguous,s=>summary=s);
                    if(summary!=""&&(match!=null||ambiguous||delay==520||timer.ElapsedMilliseconds>SearchBudgetMs))stage(summary);
                    if(timer.ElapsedMilliseconds>SearchBudgetMs)return JumpResult.TimedOut;
                    if(ambiguous)return JumpResult.Ambiguous;
                    if(match==null)continue;
                    stop.ThrowIfCancellationRequested();
                    if(shown==null) {
                        if(stop.IsCancellationRequested||!BringForward(match.Window,foreground))return JumpResult.ForegroundDenied;
                        shown=match.Window;stage("匹配窗口已置前");
                        match=Find(windows,row,false,timer,out ambiguous);
                        if(match==null || match.Window!=shown)return JumpResult.Unverified;
                    }
                    stage(match.Rank==2?"命中会话标识":"命中项目与唯一标题");
                    return Select(match,row,allowTitle,timer,stop)?JumpResult.Exact:JumpResult.Unverified;
                }
            }
            if(windows.Length>1)return JumpResult.Ambiguous;
        } catch(OperationCanceledException){return JumpResult.TimedOut;}
        catch(Exception e) {stage(SafeReport.Error(e));}
        if(linked&&row.App=="Codex")return JumpResult.LinkSent;
        return shown!=null && Active(shown) ? JumpResult.WindowOnly : JumpResult.Failed;
    }
}
