# Yearly 的 SideStore 安装与续签

## 构建与软件源

对 `main` 的 iOS 相关变更会触发 [iOS SideStore 工作流](https://github.com/NiuXiangQian/yearly/actions/workflows/ios-sidestore.yml)。也可以在同一页面选择 **Run workflow → main → Run workflow**，为同一份代码生成更高版本。

GitHub 标准 macOS Runner 使用 Xcode 构建 Release、arm64、iPhoneOS 版，包含 Share Extension 和 Action Extension。构建产物使用临时的 ad hoc 签名携带共享 Keychain entitlement。SideStore 根据手机登录的 Apple Personal Team 申请描述文件并重签，GitHub 无需 Apple 账号、证书、私钥、描述文件或家庭服务配置。

- [固定软件源 source.json](https://github.com/NiuXiangQian/yearly/releases/latest/download/source.json)
- [最新 IPA](https://github.com/NiuXiangQian/yearly/releases/latest/download/Yearly.ipa)
- [发布历史和各版下载](https://github.com/NiuXiangQian/yearly/releases)

工作流验证主 App、两个扩展、架构、最低系统、版本、资源和 IPA 完整性，再把 IPA、图标和软件源一起上传到草稿 Release，最后发布。每个版本有独立 Release 和下载地址。软件源使用包内版本及最低系统，并记录字节数和 SHA-256。工作流串行执行，旧编号重跑时跳过发布。GitHub 的 `latest` 是仓库级指针，仓库内其他类型的 Release 应取消 **Set as the latest release**。发布后短时间内仍显示旧版本时，可重新刷新软件源并检查其第一条版本。

## 首次安装

1. 根据 [SideStore 官方准备说明](https://docs.sidestore.io/docs/installation/prerequisites.html)下载 iLoader，在 iPhone 上安装 [LocalDevVPN](https://apps.apple.com/app/localdevvpn/id6755608044)。中国大陆区当前查不到该应用。若已有能下载它的 App Store 账号，可仅在「媒体与购买项目」登录该账号，SideStore 仍使用原来的签名账号。
2. USB 连接并解锁 iPhone，按系统提示信任电脑。在 iLoader 登录免费 Apple 账号并完成双重认证，选该设备，再选 **Install SideStore (Stable)**。若设备端仍缺配对文件，用 iLoader 的 **Manage Pairing File → Place** 放入 SideStore。配对文件只保存在受信任的本机及目标手机。
3. 按 [官方安装说明](https://docs.sidestore.io/docs/installation/install.html)在手机上信任开发者、启用开发者模式，并完成所需的重启。连接 Wi‑Fi，打开 LocalDevVPN 并允许创建 VPN 配置。
4. 打开 SideStore，用同一个账号登录，使用设置中提供的官方 Anisette v3 服务。在 **My Apps** 点 SideStore 的到期计数完成第一次刷新。如果 iLoader 或 SideStore 提示吊销证书，取消并核对当前证书。错误时可查看 [官方 Anisette 指南](https://docs.sidestore.io/docs/advanced/anisette)。
5. 在 **Sources** 添加固定软件源，然后安装 **Yearly SideStore**。询问扩展时保留两个扩展，分别签发描述文件。首次打开时使用隔离测试服务和账号。设备上同时安装的正式 Yearly 与独立版各自拥有容器。

## Bundle ID、Keychain 与多台设备

独立版 IPA 主 Bundle ID 为 `family.yearly.app.sidestore`，扩展后缀为 `.share` 和 `.action`。SideStore 默认可能在主 ID 后附加 Team ID，并据此改写扩展 ID 和后台任务标识。它从描述文件取得最终的 `application-identifier`，并用描述文件的 Team ID 替换三个可执行文件共享 Keychain 组的前缀。两个扩展需要各自的描述文件授权同一个访问组。每台设备第一次安装后记录实际主 ID、扩展 ID 和 Team，后续更新保持相同配置。参考 [SideStore 0.7.0-alpha 源码](https://github.com/SideStore/SideStore/tree/0.7.0-alpha/SideStore/Core/Operations/PipelineOperations)和 [Apple Keychain 访问组说明](https://developer.apple.com/documentation/security/sharing-access-to-keychain-items-among-a-collection-of-apps)。

正式 Xcode 版继续使用 `family.yearly.app` 及项目原有的[两台 Mac 共用签名流程](../ios/README.md#两台-mac-共用真机签名)。将来迁移正式版，须先验证实际重签后的主 ID、两个扩展 ID、`application-identifier` 和共享 Keychain 组与设备现有安装一致，确认原有签名有效并准备私有备份，再安排覆盖。设备本地的 `ThisDeviceOnly` 登录项须通过原设备上的实际读取验收。App 容器备份可验证普通文件，但无法证明此类钥匙串可迁移。

每台新 iPhone 都分别做一次 iLoader 安装、配对、信任和刷新。现有 Team 若能安全复用同一证书，先核对确切证书和有效期。旧证书仍在其他手机使用时，若工具要求吊销，取消该操作。也可用单独的免费账号验收独立版。Apple 免费账号限 10 个 App ID、3 台设备、每台 3 个开发 App，描述文件通常 7 天到期。独立 Yearly 含主 App 和两个扩展，占 3 个 App ID。设备同时装有正式 Yearly、SideStore 和独立 Yearly 时，先检查活跃 App 是否还有足够名额。 [Apple Personal Team 限制](https://developer.apple.com/help/account/basics/about-your-developer-account)

## 日常更新和续签

- 手机接入 Wi‑Fi、开启 LocalDevVPN 后，在 SideStore 刷新软件源并点 **Update**。无需数据线。更新后检查版本、现有登录、上传队列和两个扩展。真实家庭数据验收只读，上传及失败恢复使用隔离测试数据。
- 在 iOS 系统设置和 SideStore 设置允许 **Background App Refresh**。允许 SideStore 通知。已查阅的 SideStore 版本为自身描述文件安排到期前 24 小时、6 小时和到期时的提醒。 [到期提醒源码](https://github.com/SideStore/SideStore/blob/0.7.0-alpha/SideStore/Core/Operations/StandaloneOperations/ScheduleExpirationWarningNotificationOperation.swift)
- 手机提供相应动作时，在「快捷指令」建立每日个人自动化，选择「立即运行」。先连接 LocalDevVPN，再运行 SideStore 的 **Refresh All Apps**。如果当前 LocalDevVPN 没有可用的连接动作，手动连接后执行续签，保留到期通知。续签动作超时可能请求进入前台，iOS 也可能延迟后台任务。 [续签动作源码](https://github.com/SideStore/SideStore/blob/0.7.0-alpha/AltStore/Intents/App%20Intents/RefreshAllAppsIntent.swift)
- 配置后先手动运行快捷指令，记录刷新前后的到期时间。再将触发时间临时设在几分钟后，锁屏、拔线并观察实际执行和提醒，再设回每日时段。失败时使用 SideStore 的 **My Apps → Refresh All**，核对 Wi‑Fi、VPN、配对和 Anisette。

## 恢复与回滚

- Yearly 描述文件过期且 SideStore 仍可启动时，连 Wi‑Fi 和 LocalDevVPN，从 **My Apps** 重新签发并安装。SideStore 本身过期时，使用同一账号和配对方式在 iLoader 里覆盖安装 SideStore，恢复后刷新。系统升级后配对失效，用 [官方配对文件流程](https://docs.sidestore.io/docs/advanced/pairing-file)重新放置。
- Apple 账号登录出现 `503`、`-22441` 或 `-45063` 时，按 [SideStore 官方排障](https://docs.sidestore.io/docs/troubleshooting/common-issues#login-errors-503--22441--45063)关闭 On-Device Anisette，选可用的官方远端服务，在 **Anisette Client Configuration** 同步并保存该服务的客户端配置。需要重置 `adi.pb` 时保留自定义请求头和现有证书。
- 回滚优先在 `main` 撤回引入问题的提交，再发布新版本，使版本号继续递增。旧 IPA 仍可从历史 Release 下载，用于隔离复现。在已有数据的设备上直接装低版前，须核对本地数据格式和签名身份，核实备份可读。若 iOS 拒绝安装，保留现有 App，改用递增版本发布修复。
- 已发布但手机提示校验失败时，检查软件源第一项的下载地址、版本、大小和 SHA-256 是否与 Release 一致。扩展无法进入时，核对两个描述文件和共享 Keychain entitlement，保留全部扩展。
