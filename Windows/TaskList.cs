using System;
using System.Collections.Generic;
using System.IO;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Input;
using System.Windows.Media;
using static TaskIsland.Skin;

namespace TaskIsland;

sealed partial class Options {
    TaskFilter filter;
    bool searchOpen;
    Border? searchPanel,manualPanel;
    readonly List<Button> filters=new();
    readonly Dictionary<string,TextBlock> clocks=new();
    static readonly string[] Captions=["全部","进行中","待确认","已完成"];
    internal void FocusSearch(){
        includeRecent=true;filter=TaskFilter.All;
        if(index!=1)Go(1);
        else PopulateSearch();
        OpenSearch(true);
        taskSearch?.SelectAll();
    }
    void OpenSearch(bool open){
        searchOpen=open;
        if(searchPanel==null)return;
        ShowElement(searchPanel,open);
        if(open){
            if(manualPanel!=null)ShowElement(manualPanel,false);
            scroll.ScrollToTop();taskSearch?.Focus();
        }else{
            keyword="";appFilter=projectFilter=null;includeRecent=false;
            if(taskSearch!=null)taskSearch.Clear();
            filter=TaskFilter.All;
            PopulateSearch();
        }
        RenderResults();
    }
    void Tasks(StackPanel toolbar){
        var find=Flat("",()=>OpenSearch(!searchOpen));
        find.Content=Icon("find",18,Lilac);find.ToolTip="搜索任务与对话 (Ctrl+F)";
        Skin.Name(find,"搜索任务与对话");toolbar.Children.Add(find);
        var entry=Field("","手动任务名称");entry.MaxLength=40;
        var feedback=Note("输入简短名称。手动任务和体验任务只在本机提示。");
        void Add(){
            try{
                Config.Manual(entry.Text,Monitor.Clock());entry.Clear();
                if(manualPanel!=null)ShowElement(manualPanel,false);
                filter=TaskFilter.All;
                host.LocalChanged();
            }catch(ArgumentException ex){feedback.Text=ex.Message;feedback.Foreground=Amber;}
        }
        entry.KeyDown+=(_,e)=>{if(e.Key==Key.Enter){Add();e.Handled=true;}};
        var create=new StackPanel();
        create.Children.Add(WithAction(entry,Action("新建任务",Add,true),Flat("试跑 30 秒",()=>{
            filter=TaskFilter.All;host.Demo();if(manualPanel!=null)ShowElement(manualPanel,false);
        })));
        create.Children.Add(feedback);
        manualPanel=Detail(create);ShowElement(manualPanel,false);
        var plus=Flat("",()=>{
            bool opening=manualPanel.Visibility!=Visibility.Visible;
            if(opening&&searchOpen)OpenSearch(false);
            ShowElement(manualPanel,opening);
            if(opening){scroll.ScrollToTop();entry.Focus();}
        });
        plus.Content=Icon("add",18,Lilac);plus.ToolTip="新建手动任务或试跑";Skin.Name(plus,"新建手动任务或试跑");
        toolbar.Children.Add(plus);
        var bar=new WrapPanel();filters.Clear();
        foreach(var selection in Enum.GetValues<TaskFilter>()){
            var b=Flat(Captions[(int)selection],()=>{filter=selection;RenderResults();});
            b.Tag="FilterTab";b.Padding=new(0,0,0,10);b.Margin=new(0,0,24,0);b.BorderThickness=new(0,0,0,2);
            filters.Add(b);bar.Children.Add(b);
        }
        page.Children.Add(RuleRow(bar));
        searchPanel=Detail(new StackPanel());page.Children.Add(searchPanel);page.Children.Add(manualPanel);
        PopulateSearch();
        ShowElement(searchPanel,searchOpen);
        jumpInfo=Note(host.JumpStatus);page.Children.Add(jumpInfo);
        matches=new StackPanel();page.Children.Add(matches);
        resultStamp="";RenderResults();
    }
    void PopulateSearch(){
        var box=new StackPanel();searchPanel!.Child=box;
        var field=taskSearch=Field(keyword,"搜索任务名称、软件或项目");
        field.TextChanged+=(_,_)=>{keyword=field.Text;RenderResults();};
        box.Children.Add(WithAction(field,Flat("清空",field.Clear),Flat("收起",()=>OpenSearch(false))));
        var names=new[]{"全部软件"}.Concat(SettingsModel.Apps).Concat(new[]{"手动","体验"}).ToArray();
        var choice=new ComboBox{ItemsSource=names,SelectedIndex=Math.Max(0,Array.IndexOf(names,appFilter)),MinWidth=135};
        Skin.Name(choice,"软件筛选");
        choice.SelectionChanged+=(_,_)=>{appFilter=choice.SelectedIndex<=0?null:names[choice.SelectedIndex];RenderResults();};
        var projects=projectChoice=new ComboBox{MinWidth=120,MaxWidth=176};
        Skin.Name(projects,"项目筛选");
        projects.SelectionChanged+=(_,_)=>{
            if(updatingFilters)return;
            int i=projects.SelectedIndex;
            projectFilter=i<=0||i>projectKeys.Length?null:projectKeys[i-1];RenderResults();
        };
        box.Children.Add(Line(choice,projects,Toggle("含最近记录",includeRecent,b=>{includeRecent=b;RenderResults();})));
        box.Children.Add(Note("只搜索已启用来源近 24 小时的会话标题和本机任务。"));
    }
    void UpdateProjectMenu(Job[] rows){
        if(projectChoice==null)return;
        var projects=rows.Select(x=>x.Project??"").Distinct(StringComparer.OrdinalIgnoreCase).Order().ToArray();
        if(projectChoice.Items.Count!=0&&projects.SequenceEqual(projectKeys))return;
        updatingFilters=true;
        try{
            projectKeys=projects;
            projectChoice.Items.Clear();projectChoice.Items.Add("全部项目");
            foreach(string path in projects)projectChoice.Items.Add(new ComboBoxItem{
                Content=path==""?"无项目":Projects.Short(path),ToolTip=path});
            projectChoice.SelectedIndex=Math.Max(0,Array.IndexOf(projectKeys,projectFilter)+1);
            if(projectChoice.SelectedIndex==0)projectFilter=null;
        }finally{updatingFilters=false;}
    }
    public void RenderTasks(){
        if(index!=1)return;
        resultStamp="";RenderResults();RefreshSidebar();
    }
    void RenderResults(){
        if(index!=1||matches==null||projectChoice==null)return;
        bool history=includeRecent||keyword.Trim()!=""||appFilter!=null||projectFilter!=null;
        Job[] rows=searchOpen||history?host.Searchable.ToArray():[];
        if(searchOpen||history)UpdateProjectMenu(rows);
        var list=SettingsModel.List(history?rows:host.LiveAI.Concat(Config.LocalTasks),keyword,appFilter,projectFilter);
        summary!.Text=SettingsModel.Summary(list);
        for(int i=0;i<filters.Count;i++){
            var b=filters[i];var selected=(TaskFilter)i==filter;
            b.Content=Captions[i]+"  "+list.Count(j=>SettingsModel.Includes(j,(TaskFilter)i));
            b.Foreground=selected?Lilac:Muted;b.BorderBrush=selected?Lilac:Clear;
            b.FontWeight=selected?FontWeights.SemiBold:FontWeights.Normal;
            Skin.Name(b,b.Content.ToString()!);
        }
        var selection=list.Where(j=>SettingsModel.Includes(j,filter)).ToArray();
        int cap=history?80:selection.Length;
        var shown=selection.Take(cap).ToArray();
        var stamp=filter+"/"+host.SourceUnavailable+"/"+selection.Length+"/"+history+"/"+
            string.Join("|",shown.Select(j=>j.EventKey+j.Project+j.Title));
        if(resultStamp==stamp){
            foreach(var j in shown){
                if(clocks.TryGetValue(j.RunKey,out var t))t.Text=j.Clock(Monitor.Clock());
                if(j.Phase!="waiting"&&searchLabels.TryGetValue(j.RunKey,out var l))l.Text=j.Local?LocalStatus(j):BadgeText(j);
            }
            return;
        }
        resultStamp=stamp;matches.Children.Clear();searchLabels.Clear();taskLabels.Clear();clocks.Clear();
        if(host.SourceUnavailable)matches.Children.Add(Note("部分来源不可读，请到「添加来源」检查权限和目录。"));
        foreach(var job in shown)matches.Children.Add(TaskRow(job));
        if(shown.Length==0){
            bool unconfigured=!Config.Apps.Any(a=>a.Enabled)&&Config.LocalTasks.Count==0;
            var empty=new StackPanel{Margin=new(0,40,0,15),HorizontalAlignment=HorizontalAlignment.Center};
            empty.Children.Add(Icon("任务管理",31,Lilac));
            var hint=Note(history?"没有匹配的任务":filter!=TaskFilter.All?"此分类暂时没有任务":unconfigured?"选择要跟进的软件，或试跑一次本机任务。":"有新任务时会显示在这里。");
            hint.Margin=new(0,12,0,12);empty.Children.Add(hint);
            if(!history&&filter==TaskFilter.All){
                var actions=Line(Action(unconfigured?"添加来源":"搜索最近记录",()=>{if(unconfigured)Go(0);else FocusSearch();},true),
                    Flat("试跑 30 秒",host.Demo));
                actions.HorizontalAlignment=HorizontalAlignment.Center;empty.Children.Add(actions);
            }
            matches.Children.Add(empty);
        }
        if(selection.Length>cap)matches.Children.Add(Note("已显示 80 项，输入更具体的关键词缩小结果。"));
    }
    static string BadgeText(Job job)=>job.Phase=="done"?"已完成":job.Label;
    UIElement TaskRow(Job job){
        bool waiting=job.Phase=="waiting";
        var info=new StackPanel{VerticalAlignment=VerticalAlignment.Center,Margin=new(0,0,10,0)};
        info.Children.Add(Single(job.DisplayName,14,waiting?Color("#FFE3C6"):White,true));
        var sub=Single(job.Local?LocalStatus(job):job.App+"  ·  "+
            (string.IsNullOrEmpty(job.Project)?(job.Window==0?"本机":"窗口识别"):Projects.Short(job.Project))+
            (waiting?"  ·  "+job.Label:""),12,waiting?Color("#E6B888"):Muted);
        sub.Margin=new(0,5,0,0);info.Children.Add(sub);
        var lead=Lead(Mark(job.App),info);
        if(job.Local){
            taskLabels[job.Id]=sub;searchLabels[job.RunKey]=sub;
            var buttons=Inline();
            if(job.App=="手动")buttons.Children.Add(Flat(job.Result?"重新开始":"标为完成",()=>{
                int i=Config.LocalTasks.FindIndex(j=>j.Id==job.Id);if(i<0)return;
                var now=Monitor.Clock();var current=Config.LocalTasks[i];
                Config.LocalTasks[i]=current.Result?current with{Start=now,Updated=now,Phase="running"}:current with{Updated=now,Phase="done"};
                host.LocalChanged();
            },Lilac));
            buttons.Children.Add(Flat("移除",()=>{
                Config.LocalTasks.RemoveAll(j=>j.Id==job.Id);host.LocalChanged();
            }));
            var local=Split(lead,buttons);local.Margin=new(12,14,12,14);
            return RuleRow(local);
        }
        UIElement tail;
        if(waiting){
            var link=Single("查看问题",13,Amber,true);link.Margin=new(0,0,8,0);
            var chip=Box(Inline(link,Icon("open",14,Amber)),Color("#1CFFBA75"),9);
            chip.Padding=new(10,7,10,7);chip.VerticalAlignment=VerticalAlignment.Center;tail=chip;
            searchLabels[job.RunKey]=sub;
        }else{
            bool running=job.Phase=="running";
            var time=Single(job.Clock(Monitor.Clock()),12,Muted);
            clocks[job.RunKey]=time;time.FontFamily=new FontFamily("Consolas, Courier New");time.Margin=new(0,0,15,0);
            var badge=Single(BadgeText(job),11,running?Mint:job.Phase=="failed"?Red:Muted);
            searchLabels[job.RunKey]=badge;
            var dot=new Border{Background=Mint,Width=5,Height=5,Margin=new(0,0,6,0),CornerRadius=new(3)};
            var chip=Box(running?Inline(dot,badge):badge,running?Color("#1484E6CC"):Color("#0AFFFFFF"),14);
            chip.Padding=new(10,5,10,5);
            tail=Inline(time,chip);
        }
        var open=Tile(job.DisplayName+" "+job.Label,Split(lead,tail),()=>host.Open(job));
        open.MinHeight=74;open.Padding=new(12,12,12,12);
        open.ToolTip=job.App+" · "+job.StartedAt+(job.Project==null?"":"\n"+job.Project);
        if(waiting){
            open.Background=new LinearGradientBrush(System.Windows.Media.Color.FromArgb(24,255,186,117),
                System.Windows.Media.Color.FromArgb(5,255,186,117),10);
            open.BorderBrush=Color("#3BFFBA75");open.Margin=new(0,15,0,3);
            return open;
        }
        return RuleRow(open);
    }
}
