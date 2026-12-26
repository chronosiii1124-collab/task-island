using System;
using System.Globalization;
using System.Net.Http;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using System.Text.Json;
using System.Threading;
using System.Threading.Tasks;

namespace TaskIsland;

// The opaque binding id ties consent to one specific save, even if settings are restored.
interface IBarkVault {
    void Put(Guid binding, string key);
    (Guid Binding, string Key)? Read();
    void Remove();
}

sealed class BarkDelivery {
    const string Prefix = "https://api.day.app/";
    static readonly Uri Endpoint = new(Prefix + "push");
    static readonly HttpClient Direct = new(new HttpClientHandler {
        AllowAutoRedirect = false, UseCookies = false
    }) { Timeout = TimeSpan.FromSeconds(15), MaxResponseContentBufferSize = 16384 };

    readonly Preferences prefs;
    readonly IBarkVault vault;
    readonly HttpClient client;
    CancellationTokenSource generation = new();
    Guid? acceptedBinding;
    public bool Bound => prefs.BarkBinding is Guid id && id != Guid.Empty;
    public bool Confirmed => Bound && prefs.BarkConfirmed;
    public bool Enabled => Confirmed && prefs.BarkEnabled;
    public bool CanConfirm => !Testing && Bound && acceptedBinding == prefs.BarkBinding;
    public bool Testing {get; private set;}
    public string Message {get; private set;} = "";
    public bool Problem {get; private set;}

    public BarkDelivery(Preferences prefs, IBarkVault vault, HttpClient? client = null) {
        this.prefs = prefs;
        this.vault = vault;
        this.client = client ?? Direct;
        if (!Bound) prefs.BarkConfirmed = false;
        if (!Confirmed) prefs.BarkEnabled = false;
    }

    static bool Valid(string key) {
        if (key.Length is < 12 or > 128 || key.StartsWith("SPT_",StringComparison.OrdinalIgnoreCase)
            || key.StartsWith("UID_",StringComparison.OrdinalIgnoreCase)
            || key.StartsWith("pet-",StringComparison.OrdinalIgnoreCase)
            || key.StartsWith("YOUR_KEY",StringComparison.OrdinalIgnoreCase)) return false;
        foreach (char c in key)
            if (!char.IsAsciiLetterOrDigit(c) && c is not '-' and not '_') return false;
        return true;
    }

    // Never request a pasted URL. Discard all examples, query options and fragments.
    static string? Parse(string input) {
        if (input.Length > 4096) return null;
        var value = input.Trim();
        if (Valid(value)) return value;
        if (!value.StartsWith(Prefix,StringComparison.Ordinal) || Encoding.UTF8.GetByteCount(value)>4096) return null;
        foreach (char c in value) if (char.IsControl(c)) return null;
        var key = value[Prefix.Length..];
        var end = key.IndexOfAny(['/', '?', '#']);
        if (end >= 0) key = key[..end];
        return Valid(key) ? key : null;
    }

    bool Status(string text, bool ok = true) {
        Problem = !ok;
        Message = text;
        return ok;
    }

    void Invalidate() {
        var old = generation;
        generation = new();
        Testing = false;
        acceptedBinding = null;
        old.Cancel();
        old.Dispose();
    }

    void Reset(Guid? id) {
        Invalidate();
        prefs.BarkBinding = id;
        prefs.BarkConfirmed = prefs.BarkEnabled = false;
    }

    public bool Save(string input) {
        var key = Parse(input);
        if (key == null) {
            if (input.Contains("YOUR_KEY",StringComparison.OrdinalIgnoreCase))
                return Status("YOUR_KEY 是示例。请在 Bark 允许通知，等设备注册后，点「复制」旁的下箭头，选择「复制Key」。",false);
            if (input.TrimStart().StartsWith("curl ",StringComparison.OrdinalIgnoreCase))
                return Status("这是示例命令。请在 Bark 的「复制」菜单选择「复制Key」。",false);
            return Status("请粘贴 Bark 设备码或官方推送地址。",false);
        }
        var id = Guid.NewGuid();
        try { vault.Put(id,key); }
        catch (Exception) { return Status("未能写入 Windows 凭据管理器，原设置已保留。",false); }
        Reset(id);
        return Status("已保存。请锁屏测试，确认收到后再开启自动提醒。");
    }

    public bool Restore() {
        if (Testing || Bound) return false;
        try {
            if (vault.Read() is not {} stored || stored.Binding == Guid.Empty || !Valid(stored.Key))
                return Status("未找到有效绑定，请粘贴 Bark 设备码。",false);
            Reset(stored.Binding);
        } catch (Exception) { return Status("Windows 凭据管理器暂不可读，请稍后重试。",false); }
        return Status("已恢复本机绑定。请重新做锁屏测试，自动提醒保持关闭。");
    }

    public bool Remove() {
        try { vault.Remove(); }
        catch (Exception) { return Status("未能从 Windows 凭据管理器移除绑定，请重试。",false); }
        Reset(null);
        return Status("已移除绑定，自动提醒已关闭。");
    }

    public bool Confirm() {
        if (!CanConfirm) return false;
        acceptedBinding = null;
        prefs.BarkConfirmed = true;
        return Status(Enabled ? "已确认锁屏收到测试，自动提醒已开启。" : "已确认锁屏收到测试，可以开启自动提醒。");
    }

    public bool SetEnabled(bool on) {
        if (on && (!Confirmed || Testing)) return Status("请先发送锁屏测试并确认收到。",false);
        Invalidate();
        prefs.BarkEnabled = on;
        return Status(on ? "自动提醒已开启。任务结束或需要处理时会发送提醒。" : "自动提醒已关闭。");
    }

    public Task TestAsync() {
        if (!Bound || Testing) return Task.CompletedTask;
        acceptedBinding = null;
        var time = DateTime.Now.ToString("HH:mm:ss",CultureInfo.InvariantCulture);
        return DeliverAsync("模拟任务已完成","锁屏测试 · " + time,true);
    }

    // Only static labels can leave this machine. No title, prompt, directory, model or duration.
    public Task NotifyAsync(Job row) {
        if (!Enabled || row.Local || prefs.Opened(row))
            return Task.CompletedTask;
        var title = row.App switch {
            "Codex" => "Codex", "Orca"=>"Orca", "Muse"=>"Muse",
            "Antigravity" or "反重力" => "反重力",
            "DeepSeek Harness" or "DeepSeek" => "DeepSeek",
            _ => "Windows"
        };
        var body = row.Phase switch {
            "done" => "已完成",
            "failed" => "失败",
            "stopped" => "已停止",
            "waiting" => title=="Codex" ? "等你选择" : "等你确认",
            _ => null
        };
        return body==null ? Task.CompletedTask : DeliverAsync(title,body,false);
    }

    enum Reply { Unconfirmed, Accepted, Rejected }

    async Task<Reply> PostAsync(string key,string title,string body,CancellationToken token) {
        byte[] bytes = JsonSerializer.SerializeToUtf8Bytes(new {
            device_key=key, title, body, group="任务岛", level="active", sound="minuet"
        });
        try {
            using var content = new ByteArrayContent(bytes);
            content.Headers.ContentType = new MediaTypeHeaderValue("application/json") { CharSet="utf-8" };
            using var reply = await client.PostAsync(Endpoint,content,token);
            if ((int)reply.StatusCode is >=400 and <500) return Reply.Rejected;
            if ((int)reply.StatusCode != 200) return Reply.Unconfirmed;
            using var json = JsonDocument.Parse(await reply.Content.ReadAsByteArrayAsync(token));
            if (json.RootElement.ValueKind!=JsonValueKind.Object ||
                !json.RootElement.TryGetProperty("code",out var code) ||
                code.ValueKind!=JsonValueKind.Number || !code.TryGetInt32(out var value)) return Reply.Unconfirmed;
            return value==200 ? Reply.Accepted : Reply.Rejected;
        } catch (Exception e) when (e is HttpRequestException or OperationCanceledException or JsonException or System.IO.IOException) {
            return Reply.Unconfirmed;
        } finally { CryptographicOperations.ZeroMemory(bytes); }
    }

    // Invoked on the dispatcher. Rebinding, disabling or removing invalidates old callbacks.
    async Task DeliverAsync(string title,string body,bool test) {
        var binding = prefs.BarkBinding;
        var token = generation.Token;
        string key;
        try {
            if (vault.Read() is not {} stored || stored.Binding!=binding || !Valid(stored.Key)) {
                Status("本机绑定已变更。请重新保存设备码并做锁屏测试。",false);
                return;
            }
            key = stored.Key;
        } catch (Exception) {
            Status("无法读取设备码，请检查 Windows 凭据管理器。",false);
            return;
        }
        if (test) {
            Testing = true;
            Status("正在发送锁屏测试…");
        }
        var reply = await PostAsync(key,title,body,token);
        if (token.IsCancellationRequested || binding!=prefs.BarkBinding) return;
        if (test) Testing = false;
        else if (Testing || CanConfirm) return;
        if (reply==Reply.Accepted) {
            if (test) {
                acceptedBinding = binding;
                Status("Bark 已受理「" + body + "」。请在手机锁屏上核对时间，看到后再确认。");
            } else if (Problem) Status("Bark 已受理最新一条提醒。");
        } else Status(reply==Reply.Rejected
            ? "Bark 未受理，请检查绑定或稍后重试。"
            : "没有获得有效回执，请检查网络和手机通知栏。",false);
    }
}
