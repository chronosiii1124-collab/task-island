using System;
using System.Linq;
using System.IO;
using System.Net;
using System.Windows;
using System.Windows.Controls;
using System.Windows.Media.Imaging;
using QRCoder;
using System.Collections.Generic;
using static TaskIsland.Skin;
namespace TaskIsland;
sealed partial class Island {
    internal Board? board;
    internal void StopBoard(){board?.Dispose();board=null;}
    internal string BoardPage()=>Board.Page(Jobs.ToArray(),Monitor.Clock());
    internal static BarkVault StoreFor(bool wx)=>new(wx?"WxPusher":"ntfy");
    async void ExtraNotify(Job row){
        if(Prefs.Opened(row)||Channels.Notice(row) is not string text)return;
        foreach(bool wx in new[]{false,true}){
            if((wx?Prefs.WxBinding:Prefs.NtfyBinding) is not Guid id)continue;
            try{
                if(StoreFor(wx).Read() is {} saved && saved.Binding==id && !await Channels.Send(wx,saved.Key,text))Hint((wx?"WxPusher":"ntfy")+" 未确认送达");
            }catch(Exception){Hint("手机凭据不可读");}
        }
    }
}
sealed partial class Options {
    static void Draw(Image image,string value){
        using var qr=QRCodeGenerator.GenerateQrCode(value,QRCodeGenerator.ECCLevel.M);
        using var png=new PngByteQRCode(qr);
        using var bytes=new MemoryStream(png.GetGraphic(6));
        var bitmap=new BitmapImage();bitmap.BeginInit();bitmap.CacheOption=BitmapCacheOption.OnLoad;bitmap.StreamSource=bytes;bitmap.EndInit();bitmap.Freeze();
        image.Source=bitmap;
    }

    readonly List<Button> phoneRows=new();
    void ResizePhone(){
        foreach(var row in phoneRows)row.MinHeight=shortLayout?58:69;
    }
    readonly Dictionary<PhoneRoute,CheckBox> phoneSwitches=new();
    readonly Dictionary<PhoneRoute,TextBlock> phoneHints=new();
    StackPanel? phoneOverview,phoneDetail;
    PasswordBox? phoneField;
    Image? phoneQr;
    Action? phoneUpdate;
    PhoneRoute? route;
    int phoneGeneration;
    bool Active(PhoneRoute r)=>SettingsModel.Active(r,Config,host.board?.Active==true);

    // Configuration is separate from consent. A switch never starts a server or sends a test on its own.
    void Mobile(){
        phoneOverview=new StackPanel();
        foreach(var kind in Enum.GetValues<PhoneRoute>()){
            var (title,hint)=SettingsModel.PhoneCopy(kind);
            var copy=Copy(title,hint,out var detail);
            phoneHints[kind]=detail;
            var open=Tile("设置 "+title,copy,()=>OpenPhone(kind));
            open.ToolTip="设置 "+title;open.Padding=new(11,9,11,9);open.MinHeight=shortLayout?58:69;phoneRows.Add(open);
            var toggle=Toggle(null,Active(kind),on=>{
                if(on)OpenPhone(kind);
                else Pause(kind);
                RefreshMobile();
            });
            toggle.Margin=new(8,0,11,0);Skin.Name(toggle,title+" 开关");
            phoneSwitches[kind]=toggle;
            var row=Split(open,toggle);
            phoneOverview.Children.Add(RuleRow(row,kind!=PhoneRoute.WxPusher));
        }
        page.Children.Add(phoneOverview);RefreshMobile();
    }
    void RefreshMobile(){
        foreach(var (kind,toggle) in phoneSwitches){
            bool on=Active(kind);toggle.IsChecked=on;
            toggle.ToolTip=on?(kind==PhoneRoute.Board?"关闭看板":"关闭，保留绑定"):"先查看连接步骤";
            var hint=SettingsModel.PhoneCopy(kind).Hint;
            phoneHints[kind].Text=hint+(on?"  ·  已开启":"");
            phoneHints[kind].Foreground=on?Mint:Muted;
        }
        phoneUpdate?.Invoke();
    }
    void Pause(PhoneRoute kind){
        if(host.IsChecking)return;
        switch(kind){
            case PhoneRoute.Board:host.StopBoard();break;
            case PhoneRoute.Bark:Phone.SetEnabled(false);break;
            case PhoneRoute.Ntfy:Config.NtfyBinding=null;break;
            case PhoneRoute.WxPusher:Config.WxBinding=null;break;
        }
        host.Save();
    }
    void CloseDetail(){
        ++phoneGeneration;route=null;phoneUpdate=null;pending?.Reset();pending=null;
        if(phoneQr!=null){phoneQr.Source=null;phoneQr=null;}
        if(phoneField!=null){var old=phoneField;phoneField=null;old.Clear();}
        if(phoneDetail!=null){page.Children.Remove(phoneDetail);phoneDetail=null;}
    }
    void ClearPhone(){
        CloseDetail();
        phoneRows.Clear();phoneSwitches.Clear();phoneHints.Clear();phoneOverview=null;
    }
    void HidePhone(){
        if(index!=2||phoneOverview==null)return;
        var last=route;
        CloseDetail();summary!.Text=Descriptions[2];
        ShowElement(phoneOverview,true);RefreshMobile();scroll.ScrollToTop();
        if(last.HasValue)phoneSwitches[last.Value].Focus();
    }
    void OpenPhone(PhoneRoute kind){
        if(index!=2||phoneOverview==null)return;
        CloseDetail();route=kind;
        ShowElement(phoneOverview,false);
        var (title,hint)=SettingsModel.PhoneCopy(kind);
        summary!.Text=title+"  ·  "+hint;
        var box=phoneDetail=new StackPanel();
        var back=Flat("返回连接方式",HidePhone,Lilac);
        back.Content=Inline(Icon("back",16,Lilac),Text("  返回连接方式",13,Lilac));
        back.Padding=new(0,1,5,1);back.Margin=new(0,0,0,6);
        box.Children.Add(back);page.Children.Add(box);
        switch(kind){
            case PhoneRoute.Board:BoardSetup(box);break;
            case PhoneRoute.Bark:BarkSetup(box);break;
            default:Channel(box,kind==PhoneRoute.WxPusher);break;
        }
        RefreshMobile();scroll.ScrollToTop();Enter(box,!host.IsChecking);
        if(IsLoaded)back.Focus();
    }
    static bool HasInput(PasswordBox key){using var value=key.SecurePassword;return value.Length>0;}
    PasswordBox Secret(StackPanel panel,string name,int max){
        // PasswordBox uses a private symbol font on some systems. Keep its prompt outside that subtree.
        var field=new Grid{Margin=new(0,3,0,8)};
        var key=phoneField=new PasswordBox{MaxLength=max};
        Skin.Name(key,name);key.ToolTip=name;
        var hint=Single(name,13,Color("#9393A6"));hint.Margin=new(11,0,11,0);hint.IsHitTestVisible=false;
        key.PasswordChanged+=(_,_)=>ShowElement(hint,!HasInput(key));
        field.Children.Add(key);field.Children.Add(hint);
        panel.Children.Add(field);return key;
    }
    Image Qr(StackPanel panel){
        var qr=phoneQr=new Image{MaxHeight=192,HorizontalAlignment=HorizontalAlignment.Left};
        Skin.Name(qr,"仅供本人手机扫描，请勿分享");
        panel.Children.Add(qr);return qr;
    }
    bool ConfirmRemoval(string service)=>!host.IsChecking&&MessageBox.Show(this,
        "停用 "+service+" 并从本机移除绑定？手机上的订阅不会被删除。","移除绑定",
        MessageBoxButton.OKCancel,MessageBoxImage.Question,MessageBoxResult.Cancel)==MessageBoxResult.OK;

    void BoardSetup(StackPanel box){
        box.Children.Add(Label("用手机查看任务"));
        box.Children.Add(Note("电脑和手机连入同一可信 Wi-Fi，再用手机扫码。只显示软件、开始时间和状态，可跟进单轮任务。"));
        box.Children.Add(Note("局域网使用未加密的 HTTP。知道链接的人都能查看，30 分钟后失效。"));
        var net=host.IsChecking?new[]{IPAddress.Parse("192.168.1.3")}:Board.Addresses();
        var list=new ComboBox{Width=164,ItemsSource=net,SelectedIndex=net.Length>0?0:-1};
        Skin.Name(list,"电脑的局域网地址");
        var state=Note(net.Length==0?"没有找到局域网地址，请连接 Wi-Fi 后重试。":"");
        var qr=Qr(box);
        var start=Action("启动并扫码",()=>{
            if(host.IsChecking||list.SelectedItem is not IPAddress ip)return;
            host.StopBoard();
            try{
                host.board=new Board(ip,()=>host.Dispatcher.InvokeAsync(host.BoardPage).Task);
                Draw(qr,host.board.Url);state.Text="";
            }catch(Exception){host.StopBoard();state.Text="看板启动失败，请检查网络与防火墙。";}
            RefreshMobile();
        },true);
        start.IsEnabled=net.Length>0;
        var stop=Action("关闭看板",()=>{host.StopBoard();qr.Source=null;state.Text="看板已关闭。";RefreshMobile();});
        var reveal=Action("显示二维码",()=>{
            if(host.board?.Active!=true)return;
            try{Draw(qr,host.board.Url);}catch(Exception){state.Text="未能生成二维码，请重新开启看板。";}
            RefreshMobile();
        });
        var retry=Flat("刷新地址",()=>OpenPhone(PhoneRoute.Board));
        box.Children.Add(Line(list,start,retry,reveal,stop));
        box.Children.Add(state);
        bool previous=host.board?.Active==true;
        phoneUpdate=()=>{
            bool active=host.board?.Active==true;
            ShowElement(list,!active&&net.Length>0);ShowElement(start,!active&&net.Length>0);
            ShowElement(stop,active);ShowElement(reveal,active&&qr.Source==null);
            ShowElement(retry,!active);
            if(active)state.Text="看板已开启  ·  有效至 "+host.board!.Expires.ToString("HH:mm");
            if(!active&&previous){
                qr.Source=null;
                if(state.Text.StartsWith("看板已开启",StringComparison.Ordinal))state.Text="链接已失效，重新启动可生成新链接。";
            }
            previous=active;
        };
    }

    void BarkSetup(StackPanel box){
        var heading=Label("1   在 iPhone 上安装 Bark");
        box.Children.Add(Split(heading,Flat("App Store ↗",()=>ShowExternal("https://apps.apple.com/cn/app/id1403753865"),Lilac)));
        box.Children.Add(Note("允许锁屏通知和声音。在 Bark 首页点「复制」右侧的箭头，选择「复制Key」。"));
        box.Children.Add(Label("2   粘贴设备码或官方推送地址"));
        var key=Secret(box,"Bark 设备码",4096);
        var save=Action("保存设备码",()=>{
            if(host.IsChecking)return;
            if(Phone.Save(key.Password))key.Clear();host.Save();RefreshMobile();
        },true);
        var restore=Flat("恢复本机绑定",()=>{if(!host.IsChecking){Phone.Restore();host.Save();RefreshMobile();}},Lilac);
        var remove=Flat("移除绑定",()=>{if(ConfirmRemoval("Bark")){if(Phone.Remove())key.Clear();host.Save();RefreshMobile();}},Red);
        box.Children.Add(Line(save,restore,remove));
        box.Children.Add(Note("设备码保存在 Windows 凭据管理器。重新保存将暂停自动提醒。"));
        var testSection=new StackPanel();
        testSection.Children.Add(Label("3   锁屏测试"));
        testSection.Children.Add(Note("先锁定 iPhone。测试会向 Bark 发送设备码、固定提示文字和时间，不含项目名和对话。"));
        var test=Action("发送锁屏测试",async()=>{
            if(host.IsChecking)return;
            var request=Phone.TestAsync();RefreshMobile();await request;host.Save();
            if(!disposed&&route==PhoneRoute.Bark)RefreshMobile();
        },true);
        var confirm=Action("我已在锁屏收到",()=>{
            Phone.Confirm();host.Save();RefreshMobile();
        },true);
        testSection.Children.Add(Line(test,confirm));
        var automatic=Setting("自动提醒","完成、失败和等待确认时发送",Phone.Enabled,b=>{
            Phone.SetEnabled(b);host.Save();RefreshMobile();
        });
        testSection.Children.Add(automatic);box.Children.Add(testSection);
        var receipt=Note("");box.Children.Add(receipt);
        phoneUpdate=()=>{
            bool editing=HasInput(key);
            save.IsEnabled=!Phone.Testing&&editing;key.IsEnabled=!Phone.Testing;
            ShowElement(save,!Phone.Bound||editing);
            ShowElement(restore,!Phone.Bound&&!editing);ShowElement(remove,Phone.Bound&&!editing&&!Phone.Testing);
            ShowElement(testSection,Phone.Bound&&!editing);
            test.IsEnabled=!Phone.Testing;ShowElement(confirm,Phone.CanConfirm);
            automatic.IsChecked=Phone.Enabled;automatic.IsEnabled=!Phone.Testing;
            ShowElement(automatic,Phone.Confirmed);
            receipt.Foreground=Phone.Problem?Amber:editing?Muted:Mint;
            receipt.Text=editing&&!Phone.Problem?(Phone.Bound?"请先保存新设备码，再做锁屏测试。保存前仍沿用原绑定。":"请先保存设备码，再做锁屏测试。"):
                Phone.Testing?"正在发送测试…":Phone.Message!=""?Phone.Message:
                Phone.Enabled?"自动提醒已开启":Phone.Bound?"已保存在本机，自动提醒关闭。":"";
        };
        key.PasswordChanged+=(_,_)=>{if(route==PhoneRoute.Bark)RefreshMobile();};
    }

    SubscriptionPairing? pending;
    void Channel(StackPanel box,bool wx){
        var pair=pending=new SubscriptionPairing(wx,Island.StoreFor(wx),Config);
        int generation=phoneGeneration;
        var status=Note("");
        bool stored=false;
        try{stored=!host.IsChecking&&pair.Stored();}
        catch(Exception){status.Text="暂时无法读取 Windows 凭据管理器。";}
        box.Children.Add(Label(wx?"1   获取推送码":"1   在手机上订阅 ntfy"));
        if(wx){
            box.Children.Add(Note("在 WxPusher 获取单人推送码（SPT），再粘贴到下方。"));
            box.Children.Add(Flat("查看获取步骤 ↗",()=>ShowExternal("https://wxpusher.zjiecode.com/docs/spt.html"),Lilac));
        }else{
            box.Children.Add(Note("选择手机系统生成订阅码。Android 扫码订阅，iPhone 扫码复制订阅名后在 ntfy 里订阅。"));
        }
        var keyArea=new StackPanel();
        var key=Secret(keyArea,wx?"WxPusher 的 SPT 码":"已有订阅名，12 至 64 位",wx?164:64);
        var qr=new Image();
        bool programmatic=false;
        void Status(string text,bool ok=false){
            status.Text=text;status.Foreground=ok?Mint:Amber;
        }
        void Reset(){
            pair.Reset();qr.Source=null;
            Status("");
        }
        void SetKey(string name){
            programmatic=true;
            try{key.Password=name;}finally{programmatic=false;}
        }
        void Code(bool ios){
            if(host.IsChecking)return;
            try{
                var value=key.Password;
                if(value.Length==0)value=pair.Existing();
                if(value.Length==0)value=Guid.NewGuid().ToString("N");
                if(!Channels.Valid(false,value)){Status("请使用 12 至 64 位字母、数字、下划线或短横线。");return;}
                Reset();SetKey(value);
                Draw(qr,(ios?"":"ntfy://ntfy.sh/")+value);
                Status(ios?"扫码复制后，在 ntfy 点加号订阅。":"请用 Android 手机扫码，在 ntfy 里确认订阅。",true);
            }catch(Exception){Status("二维码生成失败，请检查本机凭据。");}
            RefreshMobile();
        }

        FrameworkElement? methods=null;
        Button? collapse=null;
        if(wx)box.Children.Add(keyArea);
        else{
            collapse=Flat("收起二维码",()=>{qr.Source=null;Status("");RefreshMobile();});
            methods=Line(Action("Android 扫码",()=>Code(false)),Action("iPhone 扫码",()=>Code(true)),
                Flat("新订阅名",()=>{
                    Reset();SetKey(Guid.NewGuid().ToString("N"));
                    Status("已生成新订阅名。请选择手机系统并重新扫码，测试前原设置不变。",true);RefreshMobile();
                },Lilac),collapse);
            box.Children.Add(methods);
            qr=Qr(box);
            keyArea.Children.Insert(0,Note("输入 12 至 64 位订阅名。订阅名和二维码请保密。"));
            box.Children.Add(Fold("已有订阅名？手动输入",keyArea));
        }
        box.Children.Add(Label("2   测试锁屏提醒"));
        box.Children.Add(Note("先锁定手机。测试会保存本机绑定、暂停自动提醒，向对应服务发送订阅凭据和固定状态文字。"));
        box.Children.Add(Note("凭据保存在 Windows 凭据管理器。提醒不含项目名或对话。"));
        var test=Action("保存并测试",async()=>{
            if(host.IsChecking||pair.Testing)return;
            try{
                var request=pair.Test(key.Password,host.Save,(channel,secret,msg)=>Channels.Send(channel,secret,msg));
                if(pair.Testing){
                    SetKey("");qr.Source=null;stored=true;Status("正在测试，自动提醒已暂停。",true);RefreshMobile();
                }
                bool ok=await request;
                if(generation!=phoneGeneration)return;
                Status(ok?"服务已受理。请在锁屏上核对测试时间，收到后再确认。":"服务未确认，请检查绑定和网络后重试。",ok);
            }catch(ArgumentException){Status(wx?"请输入有效的 SPT 码。":"请先扫码订阅，或输入已有订阅名。");}
            catch(Exception){Status("请检查 Windows 凭据管理器，稍后重试。");}
            if(generation==phoneGeneration)RefreshMobile();
        },true);
        var confirm=Action("锁屏已收到，开启提醒",()=>{
            try{
                if(!pair.Confirm()){Status("绑定已变更，请重新测试。");return;}
                host.Save();Status("自动提醒已开启。",true);
            }catch(Exception){Status("无法核对本机绑定，请重新测试。");}
            finally{RefreshMobile();}
        },true);
        var remove=Flat("停用并移除",()=>{
            if(!ConfirmRemoval(wx?"WxPusher":"ntfy"))return;
            Reset();SetKey("");
            try{pair.Remove();stored=false;Status("已从本机移除。",true);}
            catch(Exception){Status("已停用，移除失败。请检查 Windows 凭据管理器。");}
            host.Save();RefreshMobile();
        },Red);
        box.Children.Add(Line(test,confirm,remove));box.Children.Add(status);
        key.PasswordChanged+=(_,_)=>{
            if(!programmatic&&generation==phoneGeneration){Reset();RefreshMobile();}
        };
        phoneUpdate=()=>{
            key.IsEnabled=!pair.Testing;if(methods!=null)methods.IsEnabled=!pair.Testing;
            test.IsEnabled=!pair.Testing&&(stored||HasInput(key));
            if(collapse!=null)ShowElement(collapse,qr.Source!=null);
            ShowElement(remove,(stored||pair.Active)&&!pair.Testing);
            ShowElement(confirm,pair.CanConfirm);
            if(status.Text.Length==0&&stored)Status(pair.Active?"自动提醒已开启。":"检测到本机绑定，可以直接测试。",true);
        };
    }
}
