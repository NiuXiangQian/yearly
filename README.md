# Yearly

**简体中文** · [English](README.en.md)

Yearly 是一个可自行部署的家庭影像档案。照片、视频、实况照片和日记沿着同一条成长时间线归档。家人可以用 iPhone、Android 或网页浏览同一个家庭相册，也可以把一段回忆限时分享给亲友。

[界面预览](#界面预览) · [功能](#功能) · [快速开始](#快速开始) · [手机安装](#手机安装) · [部署与维护](#部署与维护)

## 界面预览

### iPhone

想知道家人刚传了什么，点「动态」。打开一张照片就能左右翻看、写补记或跳到原来的归档日期。返回后可以接着看。

| 相册 | 家人动态 | 照片预览 |
| :---: | :---: | :---: |
| <a href="docs/images/demo-ios-timeline.png"><img src="docs/images/demo-ios-timeline.png" width="230" alt="按日期展示三列影像，相册顶部可直接打开最近加入、收藏和地图"></a> | <a href="docs/images/demo-ios-updates.png"><img src="docs/images/demo-ios-updates.png" width="230" alt="动态按上传人和时间分组，圆点标出未读影像"></a> | <a href="docs/images/demo-ios-preview.png"><img src="docs/images/demo-ios-preview.png" width="230" alt="全屏照片下方可以收藏、补记、跳到归档日、编辑和分享"></a> |

<details>
<summary>查看地图、日记、搜索、家人、上传、分享与管理</summary>

| 照片地图 | 成长日记 | 智能搜索 | 家人与宠物 |
| :---: | :---: | :---: | :---: |
| <a href="docs/images/demo-ios-map.png"><img src="docs/images/demo-ios-map.png" width="175" alt="照片地图显示拍摄地点、缩略图和地点列表"></a> | <a href="docs/images/demo-ios-diary.png"><img src="docs/images/demo-ios-diary.png" width="175" alt="成长日记阅读页展示正文及关联照片"></a> | <a href="docs/images/demo-ios-search.png"><img src="docs/images/demo-ios-search.png" width="175" alt="智能搜索用一句话找回忆，结果以照片网格展示"></a> | <a href="docs/images/demo-ios-family.png"><img src="docs/images/demo-ios-family.png" width="175" alt="家人与宠物页展示孩子、其他家人和宠物档案"></a> |

| 原片上传 | 限时分享 | 照片助手 | 我的 |
| :---: | :---: | :---: | :---: |
| <a href="docs/images/demo-ios-upload.png"><img src="docs/images/demo-ios-upload.png" width="175" alt="原片上传列表显示待上传的照片"></a> | <a href="docs/images/demo-ios-share.png"><img src="docs/images/demo-ios-share.png" width="175" alt="分享管理可选择多个档案并设置分享的起始日期"></a> | <a href="docs/images/demo-ios-assistant.png"><img src="docs/images/demo-ios-assistant.png" width="175" alt="照片助手可以选择影像并整理到家人相册"></a> | <a href="docs/images/demo-ios-account.png"><img src="docs/images/demo-ios-account.png" width="175" alt="我的页面显示关联家人档案、照片助手和账号管理"></a> |

</details>

### 网页分享

亲友打开链接就能浏览只读相册。分享页与 iOS 时间线采用相同的月份和日期分组，可拖动日期轴定位，点开影像全屏浏览，或独立阅读日记。孩子档案启用成长记录后，已关联的影像可根据拍摄日期和生日显示拍摄时年龄。 [分享使用指南](docs/sharing.md)

<a href="docs/images/demo-share.png"><img src="docs/images/demo-share.png" width="680" alt="新版只读分享时间线显示家庭封面、归档月份、拍摄时年龄和左侧日期轴"></a>

截图来自运行中的 iPhone 15 模拟器和网页。家庭档案与日记为虚构示例，影像取自 Pexels 的真实摄影作品。点击图片可查看完整尺寸。 [截图与照片来源](docs/images/ios-screenshots.md)

## 功能

- **家人新上传。** 在手机底部「动态」或网页时间线的铃铛里查看家人刚传的影像，补传老照片也能找到。可以开启提醒、按相同年龄对比、看往年这周和家庭年册，或在照片下写家人补记。[通知设置与使用说明](docs/family-updates.md)

- **浏览与整理。** 按天归档照片、视频、实况和日记，按月折叠。在手机上快速滑动照片或点「时间线」，透明日期轴默认贴着右边缘展开，可在更多菜单中切换到左侧。年份标在每年 1 月 1 日的位置，点一下跳到当年最早有照片或视频的那天。也可以拖到想看的日期再松手。点「回到刚才」可以返回原位置。同一天内可混排媒体和文件夹，批量移动并调整顺序。iOS 照片地图按拍摄坐标聚合影像，点开地点可浏览同地点照片。 [存储与地图](docs/storage-and-metadata.md)
- **记录成长。** 为孩子、其他家人和宠物建立独立档案。一项回忆可关联多个档案，沿各自时间线浏览；移动端在日期旁显示当天影像中每个孩子的拍摄时年龄，档案里还可查看成长节点。生日可留空。 [人物与宠物](docs/pets.md)
- **保存原片。** iPhone 可从系统相册批量选取原件，实况照片的静态图和配对 MOV 作为同一项上传。上传队列支持暂停、重试及后台续传。原件存放于私有腾讯云 COS，日常浏览使用缩略图或压缩预览。 [iOS 上传与后台传输](ios/README.md)
- **限时分享。** 能按人物、归档日期或指定影像创建只读链接，有效期 1 小时至 7 天，可提前撤销。内容的分享权限会应用到已有链接，iOS 会为禁止分享的影像显示锁标记。 [分享范围与权限](docs/sharing.md)
- **家庭管理。** 一个部署服务一个家庭，管理员创建账号并分配成员或只读权限。服务端校验编辑权限并保留修改记录，删除的影像和日记可以从回收站恢复。

### 智能搜索与照片整理

在手机相册的搜索页点人物、宠物或媒体类型，可以直接看相关影像。输入“在海边玩沙”，文字和画面结果会陆续出现在同一张网格里，重复照片只显示一次。语义搜索会继续找出描述里没有原词的相关照片和视频。搜索沿用当前筛选和可见权限，每页 20 项，可继续向下浏览。

管理员在手机相册顶部点「整理」，可以成组核对人物与狗狗，也可以从连拍中选片。点「精选」按日期和场景挑选，保存为日记后仍可编辑，原片全部保留。

智能搜索默认关闭。启用时需在服务端配置 OpenAI 密钥和月度预算，并运行索引任务。建索引会发送照片预览或视频采样帧，实况照片使用静态图；搜索使用已保存的画面描述。 [智能搜索配置](docs/ai-search.md) · [人物匹配与相册整理](docs/face-matching.md)

## 快速开始

本地运行需要 Python 3.12、Node.js 22.12+ 和 MySQL 5.7.8+。上传和预览功能需要配置与部署服务器同地域的私有腾讯云 COS。 [MySQL 建库](docs/deployment.md#2-已有-mysql-实例创建应用库) · [COS 配置](docs/storage-and-metadata.md#腾讯云-cos)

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

2. 编辑 `.env.test`，填写测试 MySQL 的连接信息、`SESSION_SECRET` 和对象存储参数。测试库名以 `_test` 结尾，使用独立的数据库账号。可在本地生成随机 Session 密钥。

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

| 客户端 | 安装方式 |
| --- | --- |
| **iOS 16+** | 用完整 Xcode 打开 `ios/Yearly.xcodeproj`，配置自己的 Apple Team 和签名，连接已打开开发者模式的 iPhone 并运行。 [iOS 构建与签名](ios/README.md) |
| **Android 8.0+** | 用 Android Studio 打开 `android/`，或从项目根目录运行 `./scripts/android.sh release` 生成安装包。 [Android 构建与安装](android/README.md) |

在 App 中填写手机可访问、证书有效的 HTTPS 家庭站点完整地址，例如 `https://example.com/yearly/`，再用已有家庭账号登录。

## 部署与维护

后端使用 FastAPI、SQLAlchemy、Alembic 和 MySQL，Web 使用 Vue 3 与 TypeScript，原生端使用 SwiftUI 和 Jetpack Compose。正式部署使用独立的 `.env.production` 和生产数据库。Nginx 提供 HTTPS，systemd 运行 API 和视频预览工作进程。升级前先备份，再执行数据库迁移。 [部署指南](docs/deployment.md)

原始拍摄信息与手工修正分开保存，预览生成不会覆盖原件。数据库保存元数据和关联信息，完整备份还需包含各云的原件和清单。 [存储与元数据](docs/storage-and-metadata.md) · [备份与恢复](docs/backup-restore.md)

日常验证可运行以下命令。完整前后端测试使用独立的测试 MySQL。

```bash
(cd frontend && npm test && npm run build)
./scripts/test.sh
./scripts/ios.sh verify
```

[验证范围](docs/verification.md) · [部署模板](deploy/) · [管理脚本](scripts/)
