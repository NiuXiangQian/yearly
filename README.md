<h1 align="center">
  <img src="frontend/public/yearly-icon.png" width="76" alt="">
  <br>Yearly
</h1>

<p align="center">
  <strong>自托管家庭相册</strong> · iOS · Android · Web<br>按天收好全家的照片、视频、实况和日记。
</p>

<p align="center">
  <a href="README.en.md">English</a> · <a href="#功能">功能</a> · <a href="#快速开始">快速开始</a> · <a href="#手机安装">安装</a> · <a href="#部署与维护">部署</a>
</p>

<p align="center">
  <a href="docs/images/demo-ios-timeline.png"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/preview/ios-timeline-dark.webp"><img src="docs/images/preview/ios-timeline.webp" width="32%" alt="三列相册按天显示照片和拍摄时年龄，右侧展开了透明日期轴"></picture></a>
  <a href="docs/images/demo-ios-preview.png"><img src="docs/images/preview/ios-preview.webp" width="32%" alt="全屏查看母女在海边的照片，可写补记或跳到归档日"></a>
  <a href="docs/images/demo-ios-diary.png"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/preview/ios-diary-dark.webp"><img src="docs/images/preview/ios-diary.webp" width="32%" alt="成长日记《把海风装进口袋》及当天关联的照片和视频"></picture></a>
</p>

<p align="center">
  <sub>相册时间线 · 全屏看图 · 成长日记 · <a href="#界面预览">更多截图</a></sub>
</p>

## 界面预览

展开查看其他页面，点图可看原尺寸。

<details>
<summary><strong>家人动态、人物与宠物、档案详情</strong></summary>

<p align="center">
  <a href="docs/images/demo-ios-updates.png"><img src="docs/images/preview/ios-updates.webp" width="32%" alt="动态按上传批次分组，未读照片带有圆点"></a>
  <a href="docs/images/demo-ios-family.png"><img src="docs/images/preview/ios-family.webp" width="32%" alt="家人页的人物和宠物档案，可从头像进入各自的相册"></a>
  <a href="docs/images/demo-ios-profile.png"><img src="docs/images/preview/ios-profile.webp" width="32%" alt="孩子的档案详情，可查看时间线或对比同龄照片"></a>
</p>

</details>

<details>
<summary><strong>照片地图、搜索、智能整理</strong></summary>

<p align="center">
  <a href="docs/images/demo-ios-map.png"><img src="docs/images/preview/ios-map.webp" width="32%" alt="照片地图上聚合的缩略图和地点列表"></a>
  <a href="docs/images/demo-ios-search.png"><img src="docs/images/preview/ios-search.webp" width="32%" alt="搜索「海边的周末」时的筛选项和照片网格"></a>
  <a href="docs/images/demo-ios-assistant.png"><img src="docs/images/preview/ios-assistant.webp" width="32%" alt="管理员在智能整理里核对同一组照片中的人物"></a>
</p>

</details>

<details>
<summary><strong>批量上传、创建分享、访客预览</strong></summary>

<p align="center">
  <a href="docs/images/demo-ios-upload.png"><img src="docs/images/preview/ios-upload.webp" width="32%" alt="为四张待上传的照片选择人物和批次"></a>
  <a href="docs/images/demo-ios-share.png"><img src="docs/images/preview/ios-share.webp" width="32%" alt="选择要分享的人物、标题和链接有效期"></a>
  <a href="docs/images/demo-ios-guest.png"><img src="docs/images/preview/ios-guest.webp" width="32%" alt="创建链接前，访客预览用四列展示九项影像和一篇日记"></a>
</p>

</details>

<details>
<summary><strong>网页分享 · 亲友看到的只读时间线</strong></summary>

<a href="docs/images/demo-share.png"><img src="docs/images/demo-share.png" width="100%" alt="亲友打开链接看到的只读时间线，按日期展示照片、视频、实况和日记"></a>

</details>

截图来自 iPhone 15 模拟器和网页版。档案、日期与日记为虚构示例，照片来自 Pexels。[全部截图、深色版与照片署名](docs/images/ios-screenshots.md)

## 功能

- **看家人新上传的照片。** 在手机「动态」或网页时间线的铃铛里，按批次查看家人刚传的照片。补传的老照片也在这里。点「看未读」从第一张未读照片开始，点「归档日」回到它在相册里的位置。[提醒与未读设置](docs/family-updates.md)
- **按日子翻相册。** 影像和日记按归档日排列，支持按月折叠、收藏和分文件夹整理。快速滑动或点「时间线」会展开右侧的透明日期轴，可切换到左侧。年份标在 1 月 1 日，轻点可跳到当年最早有照片或视频的那一天。「回到刚才」会返回原位置。iPhone 上还可以[按拍摄地点浏览](docs/storage-and-metadata.md#ios-照片地图)。
- **记录成长。** 给孩子、家人和宠物建档，一张照片可以关联多人。填好生日并开启成长记录后，日期旁会显示孩子拍摄时的年龄。打开档案可以按年龄看照片、做同龄对比，也能回顾往年这周、翻看家庭年册。[档案与年龄](docs/pets.md#相册日期旁的宝宝年龄)
- **保存原片。** 支持批量上传、暂停和断点续传。iPhone 实况照片的静态图与配对 MOV 一起保存。浏览时优先加载缩略图和预览，原片保存在私有腾讯云 COS 桶中。[iPhone 原片上传](ios/README.md)
- **分享给亲友。** 按人物、归档日期、上传批次或指定影像生成只读链接。创建前可用四列网格预览访客能看到的内容，每页最多 20 项，支持跳页。链接有效期为 1 小时至 7 天，可提前撤销。[分享范围与权限](docs/sharing.md)
- **管理家庭成员。** 一个站点服务一个家庭。管理员为每人创建独立账号，分配成员或只读权限。可查看修改记录，也可从回收站恢复误删的影像和日记。[查看管理入口](docs/images/demo-ios-account.png)

> 手机默认开启家人新上传提醒。iPhone 使用本地通知，后台检查由 iOS 调度，提醒可能延迟。可随时打开「动态」查看未读内容。

### 智能搜索与照片整理

在相册里点人物、宠物或媒体类型筛选，也可以输入「海边的周末」。手机会把文字匹配和画面匹配放进同一个网格，结果陆续出现，同一项只显示一次。管理员在「相册 → 整理」中可以成组核对人物和狗狗，从连拍中换片，将[精选照片](docs/images/demo-ios-selection.png)保存为可编辑的日记。精选日记默认仅管理员可见。

智能搜索默认关闭。启用画面搜索需在服务端配置 OpenAI 密钥、月度预算和 Qdrant，并运行索引任务。建立索引会向 OpenAI 发送压缩照片或视频采样帧，查询时会处理搜索词与已保存的描述。[智能搜索配置与费用](docs/ai-search.md) · [人物匹配与相册整理](docs/face-matching.md)

## 快速开始

本地开发需要 Python 3.12、Node.js 22.12+ 和 MySQL 5.7.8+。上传和预览需要私有腾讯云 COS，API 和预览进程需能访问同地域的 COS 内网域名。[MySQL 建库](docs/deployment.md#2-已有-mysql-实例创建应用库) · [COS 配置](docs/storage-and-metadata.md#腾讯云-cos)

1. 安装依赖并准备测试配置。

   ```bash
   git clone https://github.com/NiuXiangQian/yearly.git
   cd yearly
   python3.12 -m venv .venv
   .venv/bin/pip install -r backend/requirements.txt
   (cd frontend && npm ci)
   cp -n .env.test.example .env.test
   chmod 600 .env.test
   ```

2. 编辑 `.env.test`，填写测试 MySQL 的连接信息、`SESSION_SECRET` 和对象存储参数。测试库名以 `_test` 结尾，使用独立的数据库账号。用以下命令生成随机会话密钥。

   ```bash
   .venv/bin/python -c 'import secrets; print(secrets.token_urlsafe(48))'
   ```

3. 执行迁移、创建首个管理员并启动。

   ```bash
   ./scripts/manage.sh test migrate
   ./scripts/manage.sh test create-admin your-admin-name
   ./scripts/start-local.sh
   ```

打开 [http://127.0.0.1:5173/](http://127.0.0.1:5173/) 登录。`Ctrl+C` 会一起停止前端、API 和视频预览进程。

## 手机安装

| 客户端 | 本地构建与安装 |
| --- | --- |
| [iOS 16+](ios/README.md) | 用 Xcode 打开 `ios/Yearly.xcodeproj`，配置自己的开发团队和签名。在 iPhone 上开启开发者模式，连接后运行「家庭相册」。 |
| [Android 8.0+](android/README.md) | 用 Android Studio 打开 `android/`。也可准备 JDK 17、Android SDK 34，在仓库根目录运行 `./android/gradlew -p android :app:assembleDebug`。 |

本地调试包位于 `android/app/build/outputs/apk/debug/app-debug.apk`。Debug 与 Release 签名不同，已安装正式版的手机请沿用原签名升级。`./scripts/android.sh release` 会通过 SSH 发布安装包。

在 App 中填写手机能访问且证书受信任的 HTTPS 站点完整地址，例如 `https://example.com/yearly/`，再用家庭账号登录。

## 部署与维护

服务端使用 FastAPI、SQLAlchemy、Alembic 和 MySQL，网页使用 Vue 3 和 TypeScript，原生客户端使用 SwiftUI 和 Jetpack Compose。

- [部署站点](docs/deployment.md) · 正式环境使用独立的 `.env.production` 和数据库。Nginx 提供 HTTPS，systemd 运行 API 和预览进程。
- [存储与元数据](docs/storage-and-metadata.md) · 原始拍摄信息与手动修正分开保存。生成预览不会改写原片。
- [备份与恢复](docs/backup-restore.md) · 升级前备份 MySQL、COS 原片和校验清单，再执行数据库迁移。只导出清单无法恢复照片。

日常验证可分别运行以下命令。完整测试需要独立的测试 MySQL，iOS 检查需要 macOS 和 Xcode。

```bash
(cd frontend && npm test && npm run build)
./scripts/test.sh
./scripts/ios.sh verify
```

[验证范围](docs/verification.md) · [部署模板](deploy/) · [管理脚本](scripts/)
