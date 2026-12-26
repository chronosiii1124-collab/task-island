using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using static TaskIsland.Skin;
namespace TaskIsland;
sealed partial class UsageCenter {
    readonly TextBox query=new(){Width=175,Padding=new Thickness(5),ToolTip="搜索任务名、模型、项目"};
    readonly ComboBox view=new(){ItemsSource=new[]{"任务明细","项目排行","模型对比","额度趋势","提醒设置","用量概览"},SelectedIndex=5,Width=112};
    readonly CheckBox merge=new(){Content="合并子代理",Foreground=White,IsChecked=true,VerticalAlignment=VerticalAlignment.Center};
    (Guid,Guid)? target;
    public void FocusTurn(MeterTurn t){
        view.SelectedIndex=0;period.SelectedIndex=3;query.Clear();merge.IsChecked=true;
        target=(t.Thread,t.Id);expanded.Add(target.Value);signature="";Update(latest,status);
    }
    internal void VerifyViews(){
        var now=Monitor.Clock();
        var example=new MeterTurn(Guid.NewGuid(),Guid.NewGuid(),"示例",now-50,now,"已完成",new TokenUsage(200,100,25,5),Project:"演示");
        var q=new UsageWindowInfo(300,10,(long)now+3000,now,"演示");
        var sample=new MeterReport([example],[q],0,false,1){Names=["演示"],History=[q with{At=now-300,Used=5},q]};
        Update(sample,"模拟");
        for(int i=0;i<view.Items.Count;i++){
            view.SelectedIndex=i;
            var root=(FrameworkElement)Content;
            root.Measure(new Size(745,660));root.Arrange(new Rect(0,0,745,660));root.UpdateLayout();
            if(body.Children.Count<(i==4?1:2))throw new System.IO.InvalidDataException();
        }
        FocusTurn(example);
    }
    void SetupReports(StackPanel controls){
        var clear=Action("清除筛选",()=>{target=null;query.Clear();signature="";limit=60;Update(latest,status);});
        var filter=Line(period,merge,query,clear);controls.Children.Add(filter);
        Skin.Name(query,"搜索任务名、模型、项目");Placeholder(query);
        void Refresh(){
            target=null;signature="";limit=60;Skin.Show(filter,view.SelectedIndex<4);
            Skin.Show(merge,view.SelectedIndex==0);
            Skin.Show(query,view.SelectedIndex<3);Skin.Show(clear,view.SelectedIndex<3);
            Update(latest,status);
        }
        view.SelectionChanged+=(_,_)=>Refresh();merge.Click+=(_,_)=>Refresh();query.TextChanged+=(_,_)=>Refresh();
        Skin.Show(filter,false);
    }
    void Report(MeterReport report,MeterTurn[] rows,double min,double now){
        if(view.SelectedIndex==3){
            foreach(var set in report.History.Where(w=>w.At>=min).GroupBy(w=>(w.Minutes,w.Plan,w.Account))){
                var series=set.OrderBy(w=>w.At).ToArray();
                var first=series.First();var last=series.Last();
                string Date(double at)=>DateTimeOffset.FromUnixTimeSeconds((long)at).ToLocalTime().ToString("MM/dd HH:mm");
                var panel=new StackPanel();
                panel.Children.Add(Text($"{last.Plan} · {last.Label}    剩余 {last.Remaining}    {Date(first.At)} — {Date(last.At)}",13,White,true));
                var chart=new System.Windows.Shapes.Polyline{Stroke=Mint,StrokeThickness=2};
                var canvas=new Canvas{Width=500,Height=92,Background=Base,Margin=new Thickness(0,10,0,8)};
                foreach(var p in series)chart.Points.Add(new Point(498*(p.At-first.At)/Math.Max(1,last.At-first.At)+1,1+p.Used*.9));
                canvas.Children.Add(chart);panel.Children.Add(new Viewbox{Child=canvas,Stretch=Stretch.Fill,Height=95});
                panel.Children.Add(Text($"跨周期净消耗 {Analytics.Observed(series):0.#} 个百分点",12,Muted));
                var estimate=Analytics.Forecast(last,series,now);
                panel.Children.Add(Text("剩余额度 100% → 0%（纵轴）  ·  "+(estimate is {} e?(e.BeforeReset?$"按本周期速度约 {e.Hours:0.0} 小时耗尽":"预计可用到重置"):"样本不足或已过期"),12,Muted));
                body.Children.Add(Box(panel,Card,10,12));
            }
            if(body.Children.Count==1)body.Children.Add(Text("本时段没有额度历史",13,Muted));
            return;
        }
        var model=view.SelectedIndex==2;
        var groups=rows.GroupBy(t=>model?(t.Model==""?"未知模型":t.Model):t.Project).ToDictionary(g=>g.Key,g=>g.Aggregate(TokenUsage.Zero,(v,t)=>v+t.Count));
        if(!model)foreach(var n in report.Names.Where(n=>n.Contains(query.Text,StringComparison.OrdinalIgnoreCase)))groups.TryAdd(n,TokenUsage.Zero);
        var high=Math.Max(1,groups.Values.Select(v=>v.Total).DefaultIfEmpty().Max());
        foreach(var (name,v) in groups.OrderByDescending(g=>g.Value.Total).Take(limit)){
            var panel=new StackPanel();
            var title=Single(name==""?"未归类项目":name,14,White,true);title.ToolTip=name;
            panel.Children.Add(Split(title,Single($"{v.Total:N0} Token",13,White,true)));
            var ratio=Math.Clamp((double)v.Total/high,0,1);
            var track=new Grid{Height=5,Margin=new(0,10,0,8)};
            track.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(ratio,GridUnitType.Star)});
            track.ColumnDefinitions.Add(new ColumnDefinition{Width=new GridLength(1-ratio,GridUnitType.Star)});
            var baseLine=new Border{CornerRadius=new(3),Background=Rule};Grid.SetColumnSpan(baseLine,2);track.Children.Add(baseLine);
            track.Children.Add(new Border{CornerRadius=new(3),Background=Mint});panel.Children.Add(track);
            panel.Children.Add(Text($"输入 {v.Input:N0}   缓存 {v.Cache?.ToString("N0")??"未知"}   输出 {v.Output:N0}",12,Muted));
            panel.Margin=new(10,13,10,13);body.Children.Add(RuleRow(panel));
        }
        if(groups.Count>limit)body.Children.Add(Action("更多",()=>{limit+=60;Update(latest,status);}));
    }
}

sealed partial class UsageCenter {
    void AlertSettings(){
        var panel=new StackPanel();
        void Choice(string label,int current,int[] options,Action<int> change){
            var menu=new ComboBox{Width=96,ItemsSource=options,SelectedItem=current};
            menu.SelectionChanged+=(_,_)=>{if(menu.SelectedItem is int value){change(value);host.Save();}};
            panel.Children.Add(Line(menu,Text("    "+label,13,White)));
        }
        panel.Children.Add(Label("仅在岛内提醒"));
        panel.Children.Add(Note("设为 0 可关闭该项提醒。提醒不会停止任务。"));
        Choice("单轮累计（万 Token）",Prefs.TaskWan,[0,1,5,10,20,50,100,500,1000,5000],n=>Prefs.TaskWan=n);
        Choice("持续消耗（分钟）",Prefs.LongMinutes,[0,5,10,15,30,60,120,180,360],n=>Prefs.LongMinutes=n);
        Choice("后台 5 分钟（万 Token）",Prefs.BackgroundWan,[0,1,5,10,20,50,100,500,1000],n=>Prefs.BackgroundWan=n);
        Choice("近一分钟相对前五分钟均速（倍）",Prefs.Spike,[0,2,3,5,8,10,15,20],n=>Prefs.Spike=n);
        void Flag(string name,bool value,Action<bool> apply){
            var f=new CheckBox{Content=name,IsChecked=value,Foreground=White,Margin=new Thickness(0,6,0,6)};
            f.Click+=(_,_)=>{apply(f.IsChecked==true);host.Save();};panel.Children.Add(f);
        }
        Flag("预计重置前耗尽",Prefs.ForecastAlert,b=>Prefs.ForecastAlert=b);
        Flag("完成时显示用量摘要",Prefs.EndSummary,b=>Prefs.EndSummary=b);
        panel.Children.Add(Label("本次监控的提醒"));
        if(!host.Alerts.Log.Any())panel.Children.Add(Note("暂无提醒，最多保留最近 60 条。"));
        foreach(var item in host.Alerts.Log)panel.Children.Add(Note(item));
        body.Children.Add(Box(panel,Card,12,14));
    }
}

sealed partial class UsageCenter {
    void Overview(MeterReport report,MeterTurn[] rows,DateTime today,long[] series){
        var column=new StackPanel();
        column.Children.Add(Text("累计 Token",12,Muted));
        var metric=Text(series.Sum().ToString("N0"),29,White,true);
        metric.Margin=new(0,3,0,0);column.Children.Add(metric);
        if(series.Any(n=>n>0)){
            var line=new System.Windows.Shapes.Polyline{Stroke=Color("#37C1A3"),StrokeThickness=2.7,StrokeLineJoin=PenLineJoin.Round};
            double top=Math.Max(1,series.Max());
            var canvas=new Canvas{Width=540,Height=88};
            for(int i=0;i<7;i++)line.Points.Add(new Point(i*89+3,83-series[i]/top*78));
            var fill=new System.Windows.Shapes.Polygon{Points=new PointCollection(line.Points),
                Fill=new LinearGradientBrush(System.Windows.Media.Color.FromArgb(84,48,182,159),System.Windows.Media.Color.FromArgb(0,48,182,159),90)};
            fill.Points.Add(new Point(537,88));fill.Points.Add(new Point(3,88));
            canvas.Children.Add(fill);canvas.Children.Add(line);
            column.Children.Add(new Viewbox{Child=canvas,Height=83,Stretch=Stretch.Fill,Margin=new(0,9,0,7)});
            var days=new Grid();
            for(int i=0;i<7;i++){
                days.ColumnDefinitions.Add(new ColumnDefinition());
                var date=today.AddDays(i-6);
                var label=Single(date.ToString("MM/dd"),11,Muted);
                label.HorizontalAlignment=i==0?HorizontalAlignment.Left:i==6?HorizontalAlignment.Right:HorizontalAlignment.Center;
                label.ToolTip=series[i].ToString("N0")+" Token";
                Grid.SetColumn(label,i);days.Children.Add(label);
            }
            column.Children.Add(days);
        }else column.Children.Add(Note("这七天暂时没有可统计的用量。"));
        body.Children.Add(Box(column,Base,15,20));
        if(report.Partial||report.CacheFailed||report.Unknown>0||status.Contains("不可读")){
            var warning=Note(status+(report.Unknown>0?"  ·  待归属 "+report.Unknown.ToString("N0")+" Token":""));
            warning.Foreground=Amber;body.Children.Add(warning);
        }
        var ranking=rows.GroupBy(t=>t.Project).ToDictionary(g=>g.Key,g=>g.Sum(t=>t.Count.Total));
        foreach(var name in report.Names)ranking.TryAdd(name,0);
        var heading=Text("项目排行",13,Muted,true);
        var more=Flat("全部项目",()=>{view.SelectedIndex=1;period.SelectedIndex=1;query.Clear();},Lilac);
        var title=Split(heading,more);title.Margin=new(0,14,0,4);body.Children.Add(title);
        foreach(var (name,amount) in ranking.OrderByDescending(p=>p.Value).ThenBy(p=>p.Key).Take(5)){
            var titleText=Single(name==""?"未归类项目":name,14);titleText.ToolTip=name;
            var row=Split(titleText,Single(amount.ToString("N0"),14,White,true));
            row.Margin=new(0,7,0,7);body.Children.Add(row);
        }
        if(ranking.Count==0)body.Children.Add(Note("当前范围内还没有项目。"));
    }
}
