using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using static TaskIsland.Skin;

namespace TaskIsland;

sealed partial class Options {
    FrameworkElement? sourceSearchPanel;
    string? openSource;
    readonly Dictionary<string,Button> sourceDetails=new();
    void ToggleSourceSearch(bool forceOpen=false){
        if(sourceSearchPanel==null||softwareSearch==null)return;
        bool open=forceOpen||sourceSearchPanel.Visibility!=Visibility.Visible;
        ShowElement(sourceSearchPanel,open);
        if(open){scroll.ScrollToTop();softwareSearch.Focus();softwareSearch.SelectAll();}
        else softwareSearch.Clear();
    }
    void Sources(StackPanel toolbar){
        var find=Flat("",()=>ToggleSourceSearch());
        find.Content=Icon("find",18,Lilac);find.ToolTip="搜索 AI 软件 (Ctrl+F)";
        Skin.Name(find,"搜索 AI 软件");toolbar.Children.Add(find);
        toolbar.Children.Add(Flat("试跑 30 秒",host.Demo,Lilac));
        ProjectPicker(page);
        AppSearch(page);
        page.Children.Add(sources);RenderSources();
    }
    void RenderSources(){
        sources.Children.Clear();statuses.Clear();badges.Clear();sourceDetails.Clear();
        foreach(var name in SettingsModel.Apps.Where(x=>Lookup.Software(x,appKeyword))){
            var old=Config.Apps.FirstOrDefault(a=>a.Name==name);
            var item=old??new Source(name+".exe",name,Enabled:false,Controls:name=="Muse");
            void Update(Source choice){
                Config.Apps.RemoveAll(a=>a.Name==name);Config.Apps.Add(choice);
                host.Change();if(choice.Enabled)host.Check(choice);
                RenderSources();
            }
            var row=new StackPanel();
            var details=new StackPanel();
            var body=Detail(details);
            bool open=name==openSource;
            ShowElement(body,open);
            var state=Note("");statuses[item.Path]=state;
            var feedback=Note("");feedback.Foreground=Amber;
            ShowElement(feedback,false);
            void Error(string text){feedback.Text=text;ShowElement(feedback,true);}
            var title=Copy(name,"",out var summaryText);
            summaryText.TextWrapping=TextWrapping.NoWrap;summaryText.TextTrimming=TextTrimming.CharacterEllipsis;
            badges[name]=summaryText;
            void Expand(){
                bool show=body.Visibility!=Visibility.Visible;
                openSource=show?name:null;
                foreach(var (app,b) in sourceDetails){
                    bool active=app==openSource;
                    b.Content=Icon(active?"up":"down",16,active?Lilac:Muted);
                    if(b.Tag is Border area)ShowElement(area,active);
                }
                if(show)body.BringIntoView();
            }
            var arrow=Flat("",Expand);
            arrow.Tag=body;arrow.ToolTip="选项与自检";arrow.Padding=new(5,4,5,4);arrow.Margin=new(0,0,8,0);
            arrow.Content=Icon(open?"up":"down",16,open?Lilac:Muted);Skin.Name(arrow,name+" 选项与自检");
            sourceDetails[name]=arrow;
            var enable=Toggle(null,item.Enabled,b=>Update(item with{Enabled=b}));
            enable.IsEnabled=Config.Workspace!="";Skin.Name(enable,"跟进 "+name);
            enable.ToolTip=!enable.IsEnabled?"请先选择项目文件夹":item.Enabled?"暂停跟进":"开始跟进";
            var entry=Tile(name+" 选项",Lead(Mark(name),title),Expand);
            var top=Split(entry,arrow,enable);
            top.Margin=new(11,11,11,11);top.MinHeight=45;
            row.Children.Add(top);row.Children.Add(body);
            var check=Action("自检",()=>{host.Check(item);RefreshStatus();});
            check.IsEnabled=item.Enabled;
            details.Children.Add(Split(state,check));
            if(name=="Muse")details.Children.Add(Note("Muse 只按窗口识别，无法区分项目。请先关闭不相关的窗口。"));
            else{
                details.Children.Add(Toggle("包含项目的子目录",item.IncludeChildren,b=>Update(item with{IncludeChildren=b})));
                details.Children.Add(Toggle("没有活动记录时，补检窗口",item.Fallback,b=>Update(item with{Fallback=b,Controls=false})));
                details.Children.Add(Toggle("仅通过窗口识别任务",item.Controls,b=>Update(item with{Controls=b,Fallback=false})));
                details.Children.Add(Note("窗口识别可能包含其他项目。跳转到对话时，请保持原软件和会话列表打开。"));
            }
            details.Children.Add(Note("匹配方式  ·  "+(Path.IsPathFullyQualified(item.Path)?item.Path:"自动匹配已打开的软件")));
            var path=Action("选择程序…",()=>{
                var file=new Microsoft.Win32.OpenFileDialog{Filter="Windows 应用程序|*.exe"};
                if(file.ShowDialog(this)!=true)return;
                if(Supported.Product(file.FileName)!=name){Error("所选程序与这款软件不匹配。");return;}
                Update(item with{Path=file.FileName});
            });
            var buttons=Line(path,Action("恢复自动匹配",()=>Update(item with{Path=name+".exe"})));
            if(old!=null)buttons.Children.Add(Flat("重置",()=>{
                if(MessageBox.Show(this,"重置 "+name+" 的识别设置并暂停跟进？","任务岛",MessageBoxButton.OKCancel,
                    MessageBoxImage.Question,MessageBoxResult.Cancel)!=MessageBoxResult.OK)return;
                Config.Apps.RemoveAll(a=>a.Name==name);host.Change();RenderSources();
            },Red));
            details.Children.Add(buttons);
            if(name=="Antigravity"){
                details.Children.Add(Note(item.SummaryDatabase==null?"默认读取本机反重力摘要库。":"已选择本机摘要库，仍按项目筛选。"));
                details.Children.Add(Line(Action("指定摘要库…",()=>{
                    var file=new Microsoft.Win32.OpenFileDialog{Filter="反重力摘要库|conversation_summaries.db",Title="选择反重力的 conversation_summaries.db"};
                    if(file.ShowDialog(this)!=true)return;
                    if(!Supported.SummaryFile(file.FileName)){Error("请选择本机的 conversation_summaries.db，避开链接。");return;}
                    Update(item with{SummaryDatabase=file.FileName});
                }),Action("恢复默认位置",()=>Update(item with{SummaryDatabase=null}))));
            }
            details.Children.Add(feedback);
            sources.Children.Add(RuleRow(row));
        }
        if(sources.Children.Count==0)sources.Children.Add(Note("没有匹配的软件。试试 Codex、Orca、反重力、DeepSeek 或 Muse。"));
        RefreshStatus();
    }
    void RefreshSources(){
        foreach(var name in SettingsModel.Apps){
            var source=Config.Apps.FirstOrDefault(a=>a.Name==name);
            if(!statuses.TryGetValue(source?.Path??name+".exe",out var state))continue;
            state.Text=source?.Enabled==true?host.States.GetValueOrDefault(source.Path,"正在检测…")+
                (host.Probes.TryGetValue(source.Path,out var p)?"\n"+p.Text(Monitor.Clock())+"\n"+host.TraceText(name):""):
                Config.Workspace==""?"先选择项目文件夹，再打开软件开关。":source!=null?"已暂停":"暂未启用";
        }
    }
}
