// Copyright (C) 2026 LWQ
// SPDX-License-Identifier: GPL-3.0-only
using System;
using System.IO;
using System.Linq;
using System.Threading.Tasks;
using System.Windows;
using System.Windows.Controls;
using static TaskIsland.Skin;

namespace TaskIsland;

sealed partial class Island {
    UsageCenter? usageCenter=>settings?.MeterPage;
    readonly CodexReader meter=new();
    MeterReport usage=MeterReport.Empty,stripUsage=MeterReport.Empty;
    bool meterBusy;
    double meterDue;
    int meterRevision;
    string meterStatus="";
    internal readonly UsageAlerts Alerts=new();
    void UsageTick(){
        if(closing||checking||meterBusy||!Prefs.UsageEnabled||Ticks<meterDue)return;
        meterDue=Ticks+3;
        _=SampleUsage();
    }
    static string UsageDir=>Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),"TaskIsland","Usage");
    internal void Recheck(bool purge){
        if(checking)return;
        if(meterBusy){MessageBox.Show("正在采集，请稍后重试");return;}
        if(purge){
            if(MessageBox.Show("清空当前采集范围的本机用量缓存？原日志会保留，重新开启监控后可重新采集。","任务岛",MessageBoxButton.YesNo)!=MessageBoxResult.Yes)return;
            try{meter.Purge(UsageDir,CodexReader.CacheScope(Prefs.UsageAllProjects?Prefs.UsageArea:null,Prefs.UsageFolder,Prefs.UsageExtra,Prefs.UsageAliases));}
            catch(Exception){MessageBox.Show("清空失败，请检查本机存储权限");return;}
            Prefs.UsageEnabled=false;

        }
        UpdateUsage();
    }
    async Task SampleUsage(){
        meterBusy=true;
        var epoch=meterRevision;
        var folder=Prefs.UsageFolder;var extra=Prefs.UsageExtra;var aliases=Prefs.UsageAliases;
        UsagePartition? partition=Prefs.UsageAllProjects ? Prefs.UsageArea:null;
        try {
            var sample=await Task.Run(()=>meter.Persistent(UsageDir,Environment.GetFolderPath(Environment.SpecialFolder.UserProfile),folder,Monitor.Clock(),partition,extra,aliases));
            if(closing||epoch!=meterRevision||!Prefs.UsageEnabled)return;
            usage=sample;stripUsage=Analytics.Families(sample);meterStatus=(sample.Partial?"部分记录待补齐":"本机日志")+(sample.Restored?" · 含历史缓存":"")+(sample.CacheFailed?" · 缓存不可写":"");
            if(!sample.Partial&&activity.Queue.Current==null&&Alerts.Check(sample,Prefs,Monitor.Clock(),Prefs.BackgroundWan>0?Desktop.ForegroundApp():null) is string message)Hint(message);
        } catch(Exception){
            if(epoch==meterRevision){meterStatus="本机记录不可读";usage=stripUsage=MeterReport.Empty;}
        } finally {
            if(epoch!=meterRevision||!Prefs.UsageEnabled)meter.ClearUsage();
            meterBusy=false;
            if(!closing) {usageCenter?.Update(usage,meterStatus);Render();}
        }
    }
    public void UpdateUsage(){
        meterRevision++;meterDue=0;
        usage=stripUsage=MeterReport.Empty;lastRender="";meterStatus="";Alerts.Clear();
        if(!meterBusy)meter.ClearUsage();
        Save();usageCenter?.Update(usage,meterStatus);UsageTick();Render();
    }
    public void OpenUsage(){
        Configure(4);
        if(usageCenter!=null)RefreshMeter(usageCenter);
    }
    internal void RefreshMeter(UsageCenter page){
        page.Update(usage,meterStatus);
        meterDue=0;UsageTick();
    }
}

sealed partial class UsageCenter:UserControl {
    readonly TextBlock summary;
    readonly Island host;
    readonly StackPanel body=new();
    readonly TextBlock pathLabel=Note("");
    readonly StackPanel advancedOptions=new();
    readonly StackPanel manualScope=new();
    readonly Border settingsBox;
    readonly StackPanel tools;
    readonly CheckBox enabled=new(){Content="本机用量监控",Foreground=White,Margin=new Thickness(0,0,20,0)};
    readonly CheckBox badge=new(){Content="收起时显示额度",Foreground=White};
    readonly ComboBox mode=new(){ItemsSource=new[]{"全部项目 · 通用","全部项目 · 分区A","全部项目 · 分区B","手动选择"},Width=162};
    bool matching,auditExpanded;
    readonly ComboBox period=new(){ItemsSource=new[]{"今日","近 7 天","近 30 天","全部"},SelectedIndex=1,Width=105};
    readonly ComboBox threshold=new(){ItemsSource=new[]{0,5,10,15,20,25,30,50},Width=65};
    MeterReport latest=MeterReport.Empty;
    string status="",signature="",scope="";
    int limit=60;
    readonly System.Collections.Generic.HashSet<(Guid,Guid)> expanded=new();
    Preferences Prefs=>host.Prefs;
    public UsageCenter(Island owner,TextBlock caption,StackPanel tools){
        host=owner;summary=caption;this.tools=tools;Foreground=White;
        var layout=new StackPanel();Content=layout;
        var controls=new StackPanel();
        settingsBox=Detail(controls);Skin.Show(settingsBox,!Prefs.UsageEnabled);
        void Settings(){
            Skin.Show(settingsBox,settingsBox.Visibility!=Visibility.Visible);
            if(settingsBox.Visibility==Visibility.Visible)settingsBox.BringIntoView();
        }
        var choose=Flat("采集设置",Settings,Lilac);
        choose.Margin=new(0,0,6,0);
        Skin.Name(view,"选择用量报表");tools.Children.Add(choose);tools.Children.Add(view);
        mode.SelectedIndex=Prefs.UsageAllProjects?(int)Prefs.UsageArea:3;
        Skin.Name(mode,"项目范围");Skin.Name(period,"统计周期");Skin.Name(threshold,"低余额百分比");
        enabled.Margin=new(0,0,0,8);
        controls.Children.Add(enabled);
        controls.Children.Add(Split(Text("采集范围",13),mode));
        manualScope.Children.Add(Line(Action("选主目录",()=>SelectFolder()),Action("添加项目",()=>AddFolder(false)),Action("关联入口",()=>AddFolder(true))));
        controls.Children.Add(manualScope);
        controls.Children.Add(pathLabel);
        controls.Children.Add(advancedOptions);
        layout.Children.Add(settingsBox);
        SetupReports(layout);
        var display=new ComboBox{ItemsSource=new[]{"剩余最少","仅低余额","周额度","短时额度"},SelectedIndex=Math.Clamp(Prefs.BadgeMode,0,3),Width=110};
        display.SelectionChanged+=(_,_)=>{Prefs.BadgeMode=display.SelectedIndex;host.Save();};
        enabled.IsChecked=Prefs.UsageEnabled;
        badge.IsChecked=Prefs.UsageBadge;
        threshold.SelectedItem=Prefs.UsageThreshold;
        Skin.Name(display,"额度显示方式");
        advancedOptions.Children.Add(badge);
        advancedOptions.Children.Add(Line(display,Text("剩余低于",12,Muted),threshold,Text("% 提示，0 关闭",12,Muted)));
        advancedOptions.Children.Add(Note("任务按开始日统计，排行按增量时间统计。切换分区时不合并数据。"));
        mode.SelectionChanged+=(_,_)=>{
            if(matching || mode.SelectedIndex<0)return;
            if(mode.SelectedIndex==3&&!Supported.DirectoryOK(Prefs.UsageFolder)) {
                matching=true;mode.SelectedIndex=(int)Prefs.UsageArea;matching=false;SelectFolder();return;
            }
            Prefs.UsageAllProjects=mode.SelectedIndex<3;
            if(Prefs.UsageAllProjects)Prefs.UsageArea=(UsagePartition)mode.SelectedIndex;
            host.UpdateUsage();
        };
        enabled.Click+=(_,_)=>{
            if(enabled.IsChecked==true&&!Prefs.UsageAllProjects&&!Supported.DirectoryOK(Prefs.UsageFolder)) {
                enabled.IsChecked=false;SelectFolder(true);return;
            }
            Prefs.UsageEnabled=enabled.IsChecked==true;host.UpdateUsage();
        };
        badge.Click+=(_,_)=>{Prefs.UsageBadge=badge.IsChecked==true;host.Save();};
        threshold.SelectionChanged+=(_,_)=>{if(threshold.SelectedItem is int n){Prefs.UsageThreshold=n;host.Save();}};
        period.SelectionChanged+=(_,_)=>{limit=60;Update(latest,status);};
        layout.Children.Add(body);
    }
    void AddFolder(bool alias){
        if(Prefs.UsageAllProjects||!Supported.DirectoryOK(Prefs.UsageFolder)){MessageBox.Show(Window.GetWindow(this),"请先选主目录。");return;}
        var picker=new Microsoft.Win32.OpenFolderDialog{Title=alias?"归入主项目":"添加独立项目"};
        if(picker.ShowDialog(Window.GetWindow(this))!=true)return;
        var dir=picker.FolderName;
        var all=(Prefs.UsageExtra??[]).Concat(Prefs.UsageAliases??[]).Append(Prefs.UsageFolder).ToArray();
        if(!Supported.DirectoryOK(dir)||!CodexReader.SameArea(dir,Prefs.UsageFolder)||all.Length>=32||all.Contains(dir,StringComparer.OrdinalIgnoreCase)){
            MessageBox.Show(Window.GetWindow(this),"请选择同分区内不同的本地目录，最多 32 个。");return;
        }
        if(alias)Prefs.UsageAliases=[..Prefs.UsageAliases??[],dir];else Prefs.UsageExtra=[..Prefs.UsageExtra??[],dir];
        host.UpdateUsage();
    }
    void SelectFolder(bool enableAfterSelection=false){
        var picker=new Microsoft.Win32.OpenFolderDialog{Title="重选主目录并重置附加项目和关联入口"};
        if(picker.ShowDialog(Window.GetWindow(this))!=true)return;
        if(!Supported.DirectoryOK(picker.FolderName)){MessageBox.Show(Window.GetWindow(this),"请选择本地实体项目目录。");return;}
        Prefs.UsageExtra=[];Prefs.UsageAliases=[];Prefs.UsageFolder=picker.FolderName;Prefs.UsageAllProjects=false;
        matching=true;mode.SelectedIndex=3;matching=false;
        if(enableAfterSelection)Prefs.UsageEnabled=true;
        enabled.IsChecked=Prefs.UsageEnabled;host.UpdateUsage();
    }
    public void Update(MeterReport report,string state){
        latest=report;status=state;
        enabled.IsChecked=Prefs.UsageEnabled;badge.IsChecked=Prefs.UsageBadge;
        var filter=Prefs.UsageAllProjects?"auto/"+Prefs.UsageArea:Prefs.UsageFolder;
        Skin.Show(tools,Prefs.UsageEnabled);
        Skin.Show(advancedOptions,Prefs.UsageEnabled);Skin.Show(manualScope,!Prefs.UsageAllProjects);
        pathLabel.Text=Prefs.UsageAllProjects?(Prefs.UsageEnabled?$"本分区自动发现 {report.Projects} 个项目 · 新项目无需手动添加":"开启后仅统计当前分区的 Codex 和 Orca 用量。"):$"{Prefs.UsageFolder} · 附加项目 {Prefs.UsageExtra?.Length} · 关联入口 {Prefs.UsageAliases?.Length}";
        var now=Monitor.Clock();
        var day=DateTime.Today;
        bool overview=view.SelectedIndex==5;
        int span=overview?1:period.SelectedIndex;
        summary.Text=!Prefs.UsageEnabled?"用量监控已关闭，选择采集范围后可开启。":
            view.SelectedIndex==4?"提醒只在本机显示，不会中断任务。":
            (overview?"最近 7 天":period.SelectedItem?.ToString())+"  ·  "+
            (Prefs.UsageAllProjects?mode.SelectedItem?.ToString():Projects.Short(Prefs.UsageFolder));
        var min=span==3?0:new DateTimeOffset(day.AddDays(span switch {1=>-6,2=>-29,_=>0})).ToUnixTimeSeconds();
        if(scope!=filter){target=null;if(query.Text.Length>0)query.Clear();}
        var data=merge.IsChecked==true && view.SelectedIndex==0 ? Analytics.Merge(report):report.Turns;
        if(view.SelectedIndex is 1 or 2 or 5 && report.Points.Length>0){
            var portions=report.Points.Where(p=>p.At>=min).GroupBy(p=>(p.Thread,p.Turn)).ToDictionary(g=>g.Key,g=>g.Aggregate(TokenUsage.Zero,(v,p)=>v+p.Count));
            data=data.Where(t=>portions.ContainsKey((t.Thread,t.Id))).Select(t=>t with{Count=portions[(t.Thread,t.Id)],Start=Math.Max(t.Start,min)}).ToArray();
        }
        var rows=data.Where(t=>t.Start>=min && (target==null||target==(t.Thread,t.Id)) &&
            (view.SelectedIndex>=3||(t.Name+" "+t.Project+" "+t.Model).Contains(query.Text.Trim(),StringComparison.OrdinalIgnoreCase))).ToArray();
        if(scope!=filter || !Prefs.UsageEnabled){expanded.Clear();scope=filter;limit=60;}
        var page=rows.Take(limit).ToArray();
        var key=report.Recovered+"/"+report.Issues+"|"+report.Conflicts+"/"+report.Compared+"|"+view.SelectedIndex+"|"+target+"|"+host.Alerts.Version+"|"+report.History.Length+"|"+report.Projects+"|"+limit+"|"+rows.Length+"|"+rows.Sum(t=>t.Count.Total)+"|"+report.Unknown+"|"+(int)(now/60)+"|"+Prefs.UsageEnabled+"|"+filter+"|"+min+"|"+state+"|"+string.Join(",",report.Windows.Select(w=>w+":"+w.Fresh(now)))+
            "|"+string.Join(";",page.Select(t=>t.Thread+"/"+t.Id+"/"+t.Count.Total+"/"+t.Phase+"/"+t.Model+"/"+t.Effort+"/"+t.Speed));
        var series=overview?SettingsModel.Week(report,day):[];
        if(overview)key+="/"+string.Join(",",series)+"/"+string.Join("|",report.Names)+"/"+
            string.Join("|",rows.GroupBy(t=>t.Project).Select(g=>g.Key+g.Sum(t=>t.Count.Total)));
        if(key==signature)return;
        signature=key;body.Children.Clear();
        if(!Prefs.UsageEnabled){
            Skin.Show(settingsBox,true);
            return;
        }
        if(overview){Overview(report,rows,day,series);return;}
        if(view.SelectedIndex==4){AlertSettings();return;}
        var totals=new StackPanel();
        var metric=Text($"{rows.Length} 项任务    {rows.Sum(t=>t.Count.Total):N0} Token",18,White,true);
        metric.Margin=new(0,0,0,5);totals.Children.Add(metric);
        var auditBody=new StackPanel();
        if(state!=""||report.Unknown>0)totals.Children.Add(Note(state+(report.Unknown>0?"    待归属 "+report.Unknown.ToString("N0")+" Token":"")));
        var gap=report.Turns.Sum(t=>t.Count.Total)-report.Points.Sum(p=>p.Count.Total);
        var audit=report.Compared==0?"无可比索引":$"已核 {report.Compared} 个会话 · 差异 {report.Conflicts}";
        auditBody.Children.Add(Note($"已核对全部时段，逐笔差额 {gap:N0} Token。"));
        if(report.Recovered+report.Issues>0)auditBody.Children.Add(Note($"分段历史 · 补回 {report.Recovered} 轮 · 待核对 {report.Issues} 个会话"));
        auditBody.Children.Add(Line(Action("重新核对",()=>host.Recheck(false)),Action("清空当前缓存",()=>host.Recheck(true)),Action("查看补回任务",()=>{view.SelectedIndex=0;period.SelectedIndex=3;query.Text="补回的历史任务";})));
        var auditPanel=Fold("自动对账  ·  "+audit,auditBody,auditExpanded);
        auditPanel.Expanded+=(_,_)=>auditExpanded=true;
        auditPanel.Collapsed+=(_,_)=>auditExpanded=false;
        if(gap!=0||report.Conflicts!=0)auditPanel.Foreground=Amber;
        totals.Children.Add(auditPanel);
        foreach(var q in report.Windows){
            var reset=q.Reset is long r ? DateTimeOffset.FromUnixTimeSeconds(r).ToLocalTime().ToString("MM-dd HH:mm"):"未知";
            totals.Children.Add(Text($"{q.Plan} · {q.Label}    {(q.Fresh(now)?"剩余":"旧快照")} {q.Remaining}    {reset} 重置",13,q.Fresh(now)?Lilac:Muted));
        }
        if(report.Windows.Length==0)totals.Children.Add(Note("尚无额度快照"));
        var summaryCard=Box(totals,Base,12,16);summaryCard.Margin=new(0,4,0,6);
        body.Children.Add(summaryCard);
        if(view.SelectedIndex>0){Report(report,rows,min,now);return;}
        if(target!=null)body.Children.Add(Action("返回全部任务",()=>{target=null;signature="";Update(latest,status);}));
        foreach(var t in page){
            var values=t.Count;
            var name=Single((Prefs.UsageAllProjects?t.Project+"   /   ":"")+t.Name,13,White,true);
            var col=new StackPanel();
            var ts=DateTimeOffset.FromUnixTimeSeconds((long)t.Start).ToLocalTime();
            name.Margin=new(0,0,0,6);col.Children.Add(name);
            col.Children.Add(Text($"{ts:MM-dd HH:mm}   {t.Phase}    {values.Total:N0} Token    {t.Model}  {t.Effort}  {t.Speed}",12,Mint));
            var details=new Expander{Header="输入与输出",Foreground=Muted,Margin=new Thickness(0,5,0,0)};
            var end=t.End is double finish ? DateTimeOffset.FromUnixTimeSeconds((long)finish).ToLocalTime().ToString("MM-dd HH:mm:ss"):"未知";
            var elapsed=t.End.HasValue||t.Phase=="进行中" ? TimeSpan.FromSeconds(Math.Max(0,(t.End??now)-t.Start)).ToString(@"d\.hh\:mm\:ss"):"未知";
            details.IsExpanded=expanded.Contains((t.Thread,t.Id));
            details.Expanded+=(_,_)=>expanded.Add((t.Thread,t.Id));
            details.Collapsed+=(_,_)=>expanded.Remove((t.Thread,t.Id));
            string Known(string text)=>text.Length>0?text:"未知";
            details.Content=Text($"开始 {ts:MM-dd HH:mm:ss}   ·   结束 {end}   ·   时长 {elapsed}\n模型 {Known(t.Model)}   ·   推理 {Known(t.Effort)}   ·   速度 {Known(t.Speed)}\n输入 {values.Input:N0}  ·  缓存 {values.Cache?.ToString("N0")??"未知"}  ·  非缓存 {(values.Input-values.Cache)?.ToString("N0")??"未知"}\n输出 {values.Output:N0}  ·  其中推理 {values.Reasoning?.ToString("N0")??"未知"}  ·  本轮订阅扣量未知",12,White);
            col.Children.Add(details);
            col.Margin=new(10,12,10,0);body.Children.Add(RuleRow(col));
        }
        if(rows.Length>limit)body.Children.Add(Action("再显示 60 项",()=>{limit+=60;Update(latest,status);}));
    }
}
