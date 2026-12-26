using System;
using System.Collections.Generic;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using static TaskIsland.StyleKit;

namespace TaskIsland;

sealed class Welcome:Window {
    readonly Island host;
    readonly ComboBox scope=new(){ItemsSource=new[]{"通用","分区A","分区B"},SelectedIndex=0,Width=100};
    readonly ComboBox project=new(){MinWidth=300,MaxWidth=420,Margin=new Thickness(0,6,0,8)};
    readonly StackPanel apps=new();
    readonly TextBlock status=Text("正在查找已安装的软件和最近项目…",13,Mint);
    readonly CheckBox usage=new(){Content="仅统计本项目的 Codex / Orca 用量",Foreground=White,IsChecked=true};
    readonly Dictionary<string,CheckBox> checks=new();
    Dictionary<string,ClientApps.State> found=new();
    List<Suggestion> recent=new();
    int generation;
    bool closed;
    public Welcome(Island owner){
        host=owner;Title="欢迎使用任务岛";Width=570;Height=Math.Min(680,SystemParameters.WorkArea.Height-20);
        Background=Base;WindowStartupLocation=WindowStartupLocation.CenterScreen;
        var body=new StackPanel{Margin=new Thickness(24)};
        Content=new ScrollViewer{Content=body,VerticalScrollBarVisibility=ScrollBarVisibility.Auto};
        body.Children.Add(Text("跟进哪些 AI 任务？",24,White,true));
        body.Children.Add(Text("无需 API Key。仅在本机查找近 30 天的项目目录，确认后才开始监控。",13,Muted));
        body.Children.Add(Line(Text("项目分区    ",13,White),scope,Action("重新检测",Scan),Action("手选目录…",Pick)));
        body.Children.Add(project);body.Children.Add(status);body.Children.Add(apps);
        body.Children.Add(Text("Muse 依赖窗口识别，可能显示其他项目。其余来源只跟进所选目录。",12,Muted));
        body.Children.Add(Line(usage));
        body.Children.Add(Text("确认后自动自检 60 秒，并运行 30 秒本地提醒体验。不会调用模型或发送手机消息。",12,Muted));
        body.Children.Add(Line(Action("确认并开始",Apply,true),Action("稍后配置",()=>{DialogResult=false;})));
        project.SelectionChanged+=(_,_)=>ShowChoices();
        scope.SelectionChanged+=(_,_)=>Scan();
        if(!host.IsChecking)Loaded+=(_,_)=>Scan();Closed+=(_,_)=>closed=true;
    }
    internal void VerifyLayout(){
        ShowChoices();
        if(checks.Count!=Supported.Names.Length||checks.Values.Any(c=>c.IsChecked==true))throw new InvalidOperationException();
        recent.Add(new("Demo","Codex",0));project.Items.Add("Demo");project.SelectedIndex=0;
        if(checks["Codex"].IsChecked!=true||checks["Muse"].IsChecked==true)throw new InvalidOperationException();
        var root=(FrameworkElement)Content;
        root.Measure(new Size(570,560));root.Arrange(new Rect(0,0,570,560));root.UpdateLayout();
    }
    async void Scan(){
        int id=++generation;
        var area=(UsagePartition)scope.SelectedIndex;
        project.Items.Clear();recent.Clear();checks.Clear();apps.Children.Clear();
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
        foreach(var path in recent.Select(r=>r.Folder).Distinct(StringComparer.OrdinalIgnoreCase).Take(20))project.Items.Add(path);
        if(project.Items.Count>0)project.SelectedIndex=0;else ShowChoices();
    }
    void Pick(){
        var dlg=new Microsoft.Win32.OpenFolderDialog{Title="选择 AI 实际使用的项目目录"};
        if(dlg.ShowDialog(this)!=true)return;
        if(!Supported.DirectoryOK(dlg.FolderName)){status.Text="请选用本地项目目录，避开根目录、用户主目录及链接。";return;}
        generation++;
        project.Items.Clear();project.Items.Add(dlg.FolderName);project.SelectedIndex=0;
    }
    void ShowChoices(){
        checks.Clear();apps.Children.Clear();
        string? path=project.SelectedItem as string;
        status.Text=path==null?"没有找到可用项目，请手选目录或切换分区。":recent.Any(r=>r.Folder.Equals(path,StringComparison.OrdinalIgnoreCase))?"已按近期项目记录推荐，可调整勾选。":"请选择要跟进的软件。";
        project.ToolTip=path;
        foreach(var name in Supported.Names){
            found.TryGetValue(name,out var state);
            bool match=recent.Any(r=>r.Folder.Equals(path,StringComparison.OrdinalIgnoreCase)&&r.App==name);
            var label=state?.Running==true?"运行中":state?.Installed==true?"已安装":"未检测到安装";
            var check=new CheckBox{Content=name+"     "+label+(match?"  ·  近期使用":""),Foreground=match?Mint:White,
                Margin=new Thickness(0,8,0,8),IsChecked=match};
            apps.Children.Add(check);checks[name]=check;
        }
    }
    void Apply(){
        if(project.SelectedItem is not string path){status.Text="请先选一个项目文件夹。";return;}
        try{FirstSetup.Apply(host.Prefs,path,checks.Where(p=>p.Value.IsChecked==true).Select(p=>p.Key),usage.IsChecked==true);}
        catch(ArgumentException){status.Text="至少勾选一个软件，并确认项目目录仍然有效。";return;}
        catch(InvalidOperationException){status.Text="已有配置，已保留。请使用设置调整。";return;}
        DialogResult=true;
    }
}
