# VideoDown

iOS app（SwiftUI，iOS 17+）：粘贴 YouTube / Instagram / X (Twitter) / Tumblr / 抖音 / TikTok 的链接（或从其它 App 的分享面板分享到 VideoDown），提取视频并下载到相册、Files 和应用内的 Library。

## 运行

```bash
brew install xcodegen        # 已安装可跳过
xcodegen generate            # 由 project.yml 生成 VideoDown.xcodeproj
open VideoDown.xcodeproj
```

在 Xcode 的 Signing & Capabilities 里给 **VideoDown 和 VideoDownShare 两个 target** 都选上你的 Team（或在 `project.yml` 中填写 `DEVELOPMENT_TEAM`），然后运行到真机。两个 target 共用 App Group `group.com.zappy.videodown`（分享扩展把链接交给主 App 用）；如果你改了 bundle id，把 `project.yml` 里的 group 名一起改成 `group.<新 bundle id>`。模拟器也能运行，但相册保存与真机行为略有差别。

运行测试（含真实联网的提取测试，以及在模拟器里真实点按界面、下载后检查 App 是否仍能响应的 UI 测试）：

```bash
xcodebuild test -scheme VideoDown -destination 'platform=iOS Simulator,name=iPhone 17'
```

只跑一部分时，用 `-only-testing:VideoDownTests`（单元和联网提取，约 1 分钟）或 `-only-testing:VideoDownUITests`（界面流程，约 9 分钟）。界面测试失败时想看现场，可以加环境变量 `TEST_RUNNER_VIDEODOWN_ARTIFACTS=<目录>`，失败时的截图和界面元素树会写到这个目录。YouTube 人机验证、抖音风控这类外部限制会让相关用例显示为跳过，而不是失败。

## 结构

```
VideoDown/
  App/          入口、Tab 根视图、AppRouter（接收分享扩展 / URL scheme 传来的链接）
  Models/       MediaItem（一个视频）、MediaFormat（一个清晰度/码流）
  Extractors/   每个站点一个 Extractor；ExtractorRegistry 负责识别链接并分发
  Networking/   HTTPClient（URLSession 封装）、WebViewFetcher（离屏 WKWebView 跑站点 JS 并截获接口响应）
  Services/     FileDownloader（分片下载）、VideoMuxer（合并音视频）、PhotoLibrarySaver、HistoryStore、DownloadManager、SiteSession（Instagram / X 的登录状态）
  Views/        HomeView（输入链接）、MediaCardView（预览/选清晰度/下载）、LibraryView（历史）、SiteLoginView（Instagram / X 网页登录）
VideoDownShare/ 分享扩展：从其它 App 的分享面板接收链接，存入 App Group 并拉起主 App
Shared/         主 App 与扩展共用的代码（SharedLinkQueue）
VideoDownTests/ 链接解析单测 + 联网的真实提取测试
```

## 各站点提取方式

| 站点 | 方式 | 备注 |
| --- | --- | --- |
| YouTube | InnerTube `player` 接口，使用 ANDROID_VR / IOS 客户端（返回未加密的直链）。社区帖子链接（`/post/…`）先用网页端的 `navigation/resolve_url` + `browse` 取帖子内容，帖子里带视频就提取那个视频 | 360p 可直接下载；720p/1080p 为分离的音视频流，下载后用 AVFoundation 无损合并。不支持直播、年龄限制视频。只有图片/投票/文字的帖子会提示“帖子里没有视频” |
| X | ① `cdn.syndication.twimg.com/tweet-result`（嵌入推文接口）② 已登录 X 时：带账号 Cookie 请求 `x.com/i/status/{id}`，从服务端渲染的页面里读出网页端 `TweetResultByRestId` 的 GraphQL 响应 ③ `api.fxtwitter.com` ④ 未登录时以游客身份读帖子页（兜底，并拿到 X 自己给出的不可见原因） | 年龄限制（成人内容）、受保护账号（需已关注）、仅登录可见的帖子：在 ⚙ 菜单里“Log in to X…”后走 ②。提示需要登录时，错误卡片上有“Log in to X”按钮，登录后自动重新获取 |
| Tumblr | 从网页抓取公开 `API_TOKEN`，调用 `/api/v2/blog/{blog}/posts/{id}/permalink`；失败时回退解析网页 | 帖子内嵌 YouTube 时自动转到 YouTube 提取器 |
| Instagram | ① 已登录：`api/v1/media/{id}/info/`（全部清晰度、私密帖）② 游客：嵌入页（按 iframe 方式请求时服务端直接渲染，含视频地址）③ 帖子页内嵌数据 ④ GraphQL（游客按 IP 限流） | 游客模式下 Instagram 对数据中心/公司出口 IP 限流严重；在 ⚙ 菜单里用网页登录后走账号配额，最稳 |
| 抖音 | ① `iesdouyin.com/share/video/{id}` 服务端数据，最多请求 3 次（第一次通常只下发 Cookie，带着 Cookie 再请求才有数据）② 都失败时离屏 WKWebView 加载 `douyin.com/video/{id}`，由抖音自己的 JS 过反爬验证并发起签名的 `aweme/v1/web/aweme/detail` 请求，App 截获响应 | 无水印直链，多码率可选；短链 `v.douyin.com/xxx` 和分享文案都能直接粘贴。网页路径遇到人机验证会在 25 秒内给出提示 |

| TikTok | 读视频页内嵌的 `__UNIVERSAL_DATA_FOR_REHYDRATION__` → `webapp.video-detail`，从 `bitrateInfo` 取各清晰度（H.264 优先），没有时退回 `playAddr`，最后才用带水印的 `downloadAddr` | 下载地址必须带网页下发的 Cookie（`tt_chain_token` 等）和 TikTok 的 Referer，否则 403；App 的解析和下载共用 Cookie 存储，会自动带上。支持 `vm.tiktok.com` / `vt.tiktok.com` / `tiktok.com/t/` 短链；图文帖会提示没有视频 |

这些站点经常改接口，提取器按站点独立拆分，坏了只需改对应文件。

## 分享扩展

在 Instagram / X / YouTube / 抖音 里点“分享”→ 选 VideoDown，扩展会把链接写进 App Group 队列并尝试拉起主 App（`videodown://open?url=...`）；主 App 回到前台时也会自动处理队列里的链接并开始提取。

## 实现细节里的坑

- YouTube 的 DASH 分离流（fMP4）在 AVFoundation 里会被报成两倍时长（`AVAssetReader` 末尾会多吐一个空 sample buffer 标记“声明的结尾”）。`VideoMuxer` 用 AVAssetReader → AVAssetWriter 逐 sample 拷贝并丢弃空 buffer，合并结果时长正确；`AVAssetExportSession` 仅作兜底。
- YouTube 对某些被大量抓取的视频（例如 “Me at the zoo”）会按 IP 返回 “Sign in to confirm you're not a bot”，应用会提示换网络重试。
- YouTube 直链需要和请求 InnerTube 时相同的 User-Agent，`MediaFormat.headers` 会带上。
- Instagram 的嵌入页用桌面 UA 直接请求只会拿到 JS 壳，用 iPhone Safari UA 或带 `Sec-Fetch-Dest: iframe` 请求才是服务端渲染版本，数据在 `contextJSON`（双重转义的 JSON）里。
- 抖音 `www.douyin.com` 有 `__ac_nonce` / acrawler 验证，接口参数要 a_bogus 签名，纯 HTTP 拿不到；离屏 WKWebView 让站点自己完成这些，App 只截获 fetch/XHR 响应。页面在不可见时 WebKit 会暂停 JS，所以 WebViewFetcher 会把 web view 以透明方式挂到窗口里。
- iOS 上抖音的详情接口走 XHR 且 `responseType` 不是文本，直接读 `responseText` 会抛错，拦截脚本必须按 `responseType` 读取。页面里的 `RENDER_DATA` 不含播放地址，不能当数据源。
- 隐藏的 web view 关闭了全屏播放、自动播放、画中画，并拦截跳转到其它 App 的自定义 scheme，结束时会停掉媒体并整体拆除。
- 调试网页提取：用 `-VideoDownWebViewLog YES` 启动可打印网页加载、页面状态和接口请求；`-VideoDownForceDouyinWebView YES` 强制抖音走网页路径（仅 Debug 构建）。
- X 的新网页端（`abs.twimg.com/x-web/…`）在服务端渲染帖子页：浏览器里不再请求帖子的 GraphQL 接口，接口响应以 JavaScript 字符串（`"{\"data\":{\"tweet_result_by_rest_id\":…}}"`，可能含 `\x3C` 这类 JS 专有转义）写在页面里。所以登录路径只需普通 HTTP 请求带上 `auth_token` / `ct0` Cookie，不用离屏 WKWebView，也不用自己算 `x-client-transaction-id`。视频在 `media_entities2[].video_info.variants`，作者在 `core.user_results.result.core.screen_name`，正文在 `details.full_text`；不存在的帖子返回 404 且 `tweet_result_by_rest_id` 没有 `result`；游客看年龄限制帖子得到 `TweetTombstone`（`BlurredMediaTombstone`）。
- 登录页（`SiteLoginView`）靠监听 Cookie 判断登录成功（X 是单页应用，登录后不一定有新的页面加载），然后把该站点域名下的 Cookie 复制到 URLSession 用的 `HTTPCookieStorage`。按域名后缀精确匹配：子串匹配会把 `netflix.com` 当成 `x.com`。“使用 Google / Apple 继续”会开弹窗，登录页为它建子 web view；X 还会尝试跳 `x-safari-https://`、`twitter://`，一律拦下。
- 登录失效时（改了密码、在别处退出了所有会话），X 会按游客身份渲染页面，并在同一个响应里用 `Set-Cookie` 删掉 `auth_token` / `ct0`。URLSession 照做，App 随即变成未登录：错误卡片提示登录已过期，并出现“Log in to X”按钮。首页在每次获取结束后都会重新读取登录状态。

- 结果卡片的封面用“填满”缩放，竖屏视频（抖音、Reels、很多 X 视频）的封面会远高于卡片。SwiftUI 的 `clipped()` 只裁画面不裁点击区域，所以封面必须加 `allowsHitTesting(false)`，否则隐藏的部分会盖住上方输入框和按钮，表现为“下载完一个就点不动了”。

- YouTube 的视频服务器会拒绝很多共享 VPN 节点的下载（HTTP 403），这时解析接口往往还能用。实测下载 IP 和解析 IP 不同并不会被拒，所以和代理分流无关。iOS 客户端的链接在被限制的 IP 上需要只有官方 App 能生成的令牌。App 遇到 403 会自动换新链接重试一次，仍被拒时提示换 VPN 节点，并附上 YouTube 看到的地址和客户端名。

## 已知限制

- 需要登录的内容只支持 X 和 Instagram（在 ⚙ 菜单里登录）；其它站点的私密/需登录内容和直播都不支持。X 账号能看到什么就能下载什么：受保护账号的帖子需要先关注，年龄限制内容取决于账号本身的年龄/敏感内容设置。
- 登录在 App 内的网页里完成。Google 可能拒绝在内嵌网页里登录（“此浏览器或应用可能不安全”），这时改用用户名/邮箱 + 密码登录 X（用 Google 注册的 X 账号可在 X 设置里先设一个密码）。
- Instagram 游客模式在公司/数据中心网络下 GraphQL 必被限流，但嵌入页路径在本机验证可用；登录后最稳。
- 分享扩展里拉起主 App 用的是 responder chain 上的 `openURL:`（Apple 未公开支持的做法）；若某个 iOS 版本不生效，链接仍在队列里，手动打开 VideoDown 即可继续。
- 下载链接有时效（YouTube 约 6 小时，Instagram/X 更短），过期后重新“Get Video”即可。
- 这类功能违反各平台服务条款，App Store 审核通常不会通过；适合自用/侧载。
