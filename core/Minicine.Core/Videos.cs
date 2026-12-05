using System.Text.Json;

namespace Minicine;

/// A video found on YouTube (recaps, season trailers), listed for the user to choose from.
public sealed record WebVideo(string Id, string Title, string Channel, double? Duration)
{
    public string Thumbnail => $"https://i.ytimg.com/vi/{Id}/mqdefault.jpg";
    public string Url => $"https://www.youtube.com/watch?v={Id}";
    public string? DurationText => Duration is { } d ? Util.Duration(d) : null;
}

/// YouTube search through yt-dlp (no API key). Results are cached for the session; nothing is chosen automatically.
/// Mirrors macos/Sources/Minicine/Videos.swift.
public static class VideoSearch
{
    static readonly Dictionary<string, Task<IReadOnlyList<WebVideo>>> results = [];
    public static bool Available => Tools.Find("yt-dlp") is not null;

    /// On a show's page: recaps of the season before the one you're up to, and trailers for the one you're on.
    public static IReadOnlyList<(string Label, string Query)> QueriesFor(string show, int season) =>
        [.. season > 1 ? [($"Season {season - 1} recaps", $"{show} season {season - 1} recap")] : Array.Empty<(string, string)>(),
         ($"Season {season} trailers", $"{show} season {season} trailer")];

    public static Task<IReadOnlyList<WebVideo>> SearchAsync(string query)
    {
        lock (results)
        {
            if (!results.TryGetValue(query, out var t)) results[query] = t = Run(query);
            return t;
        }
    }

    static async Task<IReadOnlyList<WebVideo>> Run(string query)
    {
        if (Tools.Find("yt-dlp") is not { } yt) return [];
        try
        {
            var (o, _) = await Tools.Run(yt, ["--flat-playlist", "--no-warnings", "-J", $"ytsearch10:{query}"], 30_000);
            using var doc = JsonDocument.Parse(o);
            static string? S(JsonElement e, string k) => e.TryGetProperty(k, out var v) && v.ValueKind == JsonValueKind.String ? v.GetString() : null;
            return doc.RootElement.GetProperty("entries").EnumerateArray()
                .Where(e => S(e, "id") is not null && S(e, "title") is not null)
                .Select(e => new WebVideo(S(e, "id")!, S(e, "title")!, S(e, "channel") ?? S(e, "uploader") ?? "",
                    e.TryGetProperty("duration", out var d) && d.ValueKind == JsonValueKind.Number ? d.GetDouble() : null))
                .ToList();
        }
        catch { return []; }
    }
}

/// The YouTube embed page for trailers and recaps, for the apps' web views. YouTube refuses to embed in a page with
/// no origin, so it is loaded with https://isaacrowntree.com as its base URL (Minicine's site), as on the Mac.
public static class TrailerPage
{
    public const string BaseUrl = "https://isaacrowntree.com/minicine/";

    /// A page that plays `videoId` filling the view: muted (banner) or with sound, looping or not, and that reports
    /// "ended" / "playing" / "error" to the host through window.chrome.webview (WebView2) or webkit message handlers.
    public static string Html(string videoId, bool muted, bool controls) => Template
        .Replace("%ID%", Uri.EscapeDataString(videoId)).Replace("%MUTE%", muted ? "1" : "0").Replace("%CONTROLS%", controls ? "1" : "0");

    const string Template = """
        <!doctype html><html><head><meta charset="utf-8"><style>html,body{margin:0;height:100%;background:#000;overflow:hidden}
        #p{position:absolute;inset:0;width:100%;height:100%}</style></head><body><div id="p"></div>
        <script>
        function post(m){try{window.chrome.webview.postMessage(m)}catch(e){}try{window.webkit.messageHandlers.minicine.postMessage(m)}catch(e){}}
        var player;
        function onYouTubeIframeAPIReady(){player=new YT.Player('p',{host:'https://www.youtube-nocookie.com',videoId:'%ID%',
          playerVars:{autoplay:1,mute:%MUTE%,controls:%CONTROLS%,rel:0,playsinline:1,modestbranding:1,iv_load_policy:3,origin:'https://isaacrowntree.com'},
          events:{onStateChange:function(e){if(e.data==0)post('ended');if(e.data==1)post('playing')},onError:function(){post('error')}}})}
        function setMuted(m){if(player){m?player.mute():player.unMute()}}
        function pause(){if(player)player.pauseVideo()}
        function play(){if(player)player.playVideo()}
        </script><script src="https://www.youtube.com/iframe_api"></script></body></html>
        """;
}
