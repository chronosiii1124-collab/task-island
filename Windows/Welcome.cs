using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using static TaskIsland.Skin;

namespace TaskIsland;

sealed partial class Welcome:Window {
    sealed record Candidate(string Path) {
        public override string ToString()=>"项目    /    "+Projects.Short(Path);
    }
    readonly Island host;
    readonly ComboBox scope=new(){ItemsSource=new[]{"通用","分区A","分区B"},SelectedIndex=0,Width=100};
    readonly ComboBox project=new(){MinHeight=42,Margin=new(0,12,0,6)};
    readonly StackPanel apps=new();
    readonly TextBlock status=Note("正在查找已安装的软件和最近项目…");
    readonly CheckBox usage=new(){Content="仅统计本项目的 Codex / Orca 用量",IsChecked=true,Padding=new(4,1,4,1)};
    readonly Dictionary<string,CheckBox> checks=new();
    Dictionary<string,ClientApps.State> found=new();
    List<Suggestion> recent=new();
    int generation;
    bool closed;
    public Welcome(Island owner){
        host=owner;Title="欢迎使用任务岛";
        var layout=new DockPanel{Margin=new(26,42,26,18)};
        Frame(this,host,layout,488,558,416,390);
        var footer=new StackPanel();
        footer.Children.Add(usage);
        var later=Flat("稍后设置",()=>DialogResult=false,White);
        var start=Action("开始使用   →",Apply,true);
        var buttons=Split(later,start);buttons.Margin=new(0,10,0,0);
        footer.Children.Add(buttons);footer.Margin=new(0,7,0,0);
        DockPanel.SetDock(footer,Dock.Bottom);layout.Children.Add(footer);
        var body=new StackPanel{Margin=new(1,0,2,1)};
        layout.Children.Add(new ScrollViewer{Content=body,VerticalScrollBarVisibility=ScrollBarVisibility.Auto});
        body.Children.Add(Text("跟进哪些 AI 任务？",22,White,true));
        body.Children.Add(status);
        Skin.Name(scope,"项目分区");Skin.Name(project,"最近项目");
        var tools=Split(scope,Flat("重新检测",Scan),Flat("手选目录…",Pick,Lilac));
        scope.HorizontalAlignment=HorizontalAlignment.Left;
        body.Children.Add(tools);body.Children.Add(project);body.Children.Add(apps);
        var detail=Note("仅在本机查找近 30 天的项目。确认后开始 60 秒来源自检和 30 秒体验，不会调用模型或发送手机消息。");
        body.Children.Add(Fold("数据范围与试跑说明",detail));
        project.SelectionChanged+=(_,_)=>ShowChoices();
        scope.SelectionChanged+=(_,_)=>Scan();
        if(!host.IsChecking)Loaded+=(_,_)=>Scan();Closed+=(_,_)=>closed=true;
    }
    internal void VerifyLayout(){
        ShowChoices();
        if(checks.Count!=Supported.Names.Length||checks.Values.Any(c=>c.IsChecked==true))throw new InvalidOperationException();
        recent.Add(new("Demo","Codex",0));project.Items.Add(new Candidate("Demo"));project.SelectedIndex=0;
        if(checks["Codex"].IsChecked!=true||checks["Muse"].IsChecked==true)throw new InvalidOperationException();
        var root=(FrameworkElement)Content;
        root.Measure(new Size(570,560));root.Arrange(new Rect(0,0,570,560));root.UpdateLayout();
    }
    async void Scan(){
        int id=++generation;
        var area=(UsagePartition)scope.SelectedIndex;
        project.Items.Clear();recent.Clear();checks.Clear();apps.Children.Clear();Skin.Show(project,false);
        status.Text="正在检测… 也可以手选目录";
        var result=await Task.Run(()=>{
            var software=new Dictionary<string,ClientApps.State>();
            var projects=new List<Suggestion>();
            try{software=ClientApps.Discover();}catch(Exception){}
            try{projects=CodexReader.Suggestions(Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),area,Monitor.Clock());}catch(Exception){}
            return (software,projects);
        });
        if(closed||generation!=id)return;
        found=result.software;recent=result.projects;
        foreach(var path in recent.Select(r=>r.Folder).Distinct(StringComparer.OrdinalIgnoreCase).Take(20))project.Items.Add(new Candidate(path));
        if(project.Items.Count>0)project.SelectedIndex=0;else ShowChoices();
    }
    void Pick(){
        var dlg=new Microsoft.Win32.OpenFolderDialog{Title="选择 AI 实际使用的项目目录"};
        if(dlg.ShowDialog(this)!=true)return;
        if(!Supported.DirectoryOK(dlg.FolderName)){status.Text="请选用本地项目目录，避开根目录、用户主目录及链接。";return;}
        generation++;
        project.Items.Clear();project.Items.Add(new Candidate(dlg.FolderName));project.SelectedIndex=0;
    }
    void ShowChoices(){
        checks.Clear();apps.Children.Clear();
        string? path=(project.SelectedItem as Candidate)?.Path;
        var additional=new StackPanel();
        var detected=found.Values.Count(s=>s.Installed||s.Running);
        bool matches=recent.Any(r=>r.Folder.Equals(path,StringComparison.OrdinalIgnoreCase));
        status.Text=path==null?"尚未找到项目，请手选目录或切换分区。":
            (detected>0?$"已找到 {detected} 款软件。":"请选择要跟进的软件。")+"确认后开始 30 秒体验。";
        project.ToolTip=path;Skin.Show(project,path!=null);
        foreach(var name in SettingsModel.Apps){
            found.TryGetValue(name,out var state);
            bool match=recent.Any(r=>r.Folder.Equals(path,StringComparison.OrdinalIgnoreCase)&&r.App==name);
            bool available=state?.Running==true||state?.Installed==true;
            string label=name=="Muse"?"仅识别窗口，可能包含其他项目":
                (state?.Running==true?"运行中":available?"已安装":"未检测到安装")+(match?" · 近期使用":"");
            var check=Setting(name,label,match,_=>{},Mark(name));check.IsEnabled=path!=null;
            check.Padding=new(5,7,6,7);check.MinHeight=60;
            var group=match||available||(!matches&&detected==0)?apps:additional;
            group.Children.Add(RuleRow(check));checks[name]=check;
        }
        if(additional.Children.Count>0)apps.Children.Add(Fold("其他软件",additional));
    }
    void Apply(){
        if(project.SelectedItem is not Candidate candidate){status.Text="请先选一个项目文件夹。";return;}
        try{FirstSetup.Apply(host.Prefs,candidate.Path,checks.Where(p=>p.Value.IsChecked==true).Select(p=>p.Key),usage.IsChecked==true);}
        catch(ArgumentException){status.Text="至少勾选一个软件，并确认项目目录仍然有效。";return;}
        catch(InvalidOperationException){status.Text="已有配置，已保留。请使用设置调整。";return;}
        DialogResult=true;
    }
}
