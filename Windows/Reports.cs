using System;
using System.Linq;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media;
using static TaskIsland.StyleKit;
namespace TaskIsland;
sealed partial class UsageCenter {
    readonly TextBox query=new(){Width=175,Padding=new Thickness(5),ToolTip="搜索任务名、模型、项目"};
    readonly ComboBox view=new(){ItemsSource=new[]{"任务明细","项目排行","模型对比","额度趋势","提醒设置"},SelectedIndex=0,Width=115};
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
            if(body.Children.Count<2)throw new System.IO.InvalidDataException();
        }
        FocusTurn(example);
    }
    void SetupReports(StackPanel controls){
        controls.Children.Add(Line(view,merge,query,Action("清除筛选",()=>{target=null;query.Clear();Refresh();})));
        void Refresh(){target=null;signature="";limit=60;Update(latest,status);}
        view.SelectionChanged+=(_,_)=>{merge.IsEnabled=view.SelectedIndex==0;query.IsEnabled=view.SelectedIndex<3;Refresh();};merge.Click+=(_,_)=>Refresh();query.TextChanged+=(_,_)=>Refresh();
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
                canvas.Children.Add(chart);panel.Children.Add(canvas);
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
            panel.Children.Add(Text($"{name}     {v.Total:N0} Token",14,White,true));
            panel.Children.Add(new ProgressBar{Maximum=high,Value=v.Total,Height=5,Foreground=Mint,Background=Base,Margin=new Thickness(0,6,0,6)});
            panel.Children.Add(Text($"输入 {v.Input:N0}   缓存 {v.Cache?.ToString("N0")??"未知"}   输出 {v.Output:N0}",12,Muted));
            body.Children.Add(Box(panel,Card,8,10));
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
        panel.Children.Add(Text("仅在岛内提醒 · 0 表示关闭 · 不会停止任务",14,Mint,true));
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
        panel.Children.Add(Text("本次监控的提醒 · 最近 60 条",14,Mint,true));
        foreach(var item in host.Alerts.Log)panel.Children.Add(Text(item,12,White));
        body.Children.Add(Box(panel,Card,12,14));
    }
}
