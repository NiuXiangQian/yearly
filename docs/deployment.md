# 部署到已有 MySQL 与 Nginx

**简体中文** | [English](en/deployment.md) · [返回首页](../README.md)

家人新上传提醒需将数据库迁移到 `0041_upload_batches`。网页推送可选，VAPID 私钥和 HTTPS 配置见[家人新上传与回顾](family-updates.md)。

## 环境选择

本地测试使用 `.env.test`、`yearly_test` 与测试数据库账号，启动命令为 `scripts/start-local.sh`。正式部署使用 `.env.production`、`yearly` 与正式数据库账号。两套配置均使用 MySQL，页面和健康检查显示当前环境。以下步骤针对正式环境，首次数据库初始化完成后可跳过建库与建表步骤。

## 当前线上入口

当前站点统一使用 `https://refblogs.com/yearly/`，`yearly.refblogs.com` 自 2026-11-12 起废弃，服务器对旧域名返回 HTTP 410。后续发布仅构建和切换 `/yearly/` 子路径版本，不再部署旧域名的根路径版本。网页、App 的站点地址和分享链接均使用上述 HTTPS 入口。

前端构建设置 `VITE_SHARE_ORIGIN=https://refblogs.com`，执行 `npm run build -- --base /yearly/`；后端对应 `ALLOWED_ORIGIN=https://refblogs.com`、`APP_BASE_PATH=/yearly`。旧站点配置中仍被 HTTPS 入口引用的共享限流区应保留，停用旧入口不删除数据库、媒体或历史发布备份。

## 1. 运行依赖

Linux、Python 3.12、Node.js 22.12+、已有 MySQL 5.7.8+、已有 Nginx。JSON 字段要求 MySQL 至少 5.7.8，推荐最新 5.7 补丁版本。无需 Docker，也无需新建 MySQL / Nginx 容器。建议数据库时间保持 UTC，拍摄当地时间单独按 DATETIME 保存。

将仓库放在 `/opt/yearly`，创建系统用户 `yearly`。Nginx 运行用户需能读取 `frontend/dist`，`.env.production` 权限设为 600、归 `yearly` 所有。应用源码与 venv 为只读运行，API 不落地媒体；视频预览工作进程需要临时目录空间（至少容纳当前原件与压缩副本），处理后自动清理。

```bash
cd /opt/yearly
python3.12 -m venv .venv
.venv/bin/pip install -r backend/requirements.txt
cp .env.production.example .env.production
chmod 600 .env.production
# 使用 secrets.token_urlsafe(48) 生成 SESSION_SECRET，填入 .env.production，妥善保管。
```

`.env.production` 必须使用 `APP_ENV=production`、`COOKIE_SECURE=true`，`ALLOWED_ORIGIN` 精确匹配页面 HTTPS origin，不带末尾 `/`。本地测试环境使用 APP_ENV=test 和独立 .env.test 关闭 Secure Cookie。应用在生产启动时验证该约束。数据库密码中的特殊字符需 URL 编码，禁止将 .env.production 提交到版本控制。

新登录的会话默认有效 30 天。升级时将现有部署配置中的 `SESSION_HOURS` 更新为 `720` 并重启 API。已有会话沿用签发时的到期时间，下次登录会获得新的有效期。

## 2. 已有 MySQL 实例创建应用库

由数据库管理员在新实例首次初始化时执行。已完成初始化的部署可以跳过此步骤。两套密码应独立生成。

```sql
CREATE DATABASE yearly CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE DATABASE yearly_test CHARACTER SET utf8mb4 COLLATE utf8mb4_unicode_ci;
CREATE USER 'yearly_app'@'%' IDENTIFIED BY 'REPLACE_WITH_RANDOM_PRODUCTION_PASSWORD' REQUIRE SSL;
CREATE USER 'yearly_test_app'@'%' IDENTIFIED BY 'REPLACE_WITH_RANDOM_TEST_PASSWORD' REQUIRE SSL;
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES
  ON `yearly`.* TO 'yearly_app'@'%';
GRANT SELECT, INSERT, UPDATE, DELETE, CREATE, ALTER, DROP, INDEX, REFERENCES
  ON `yearly\_test`.* TO 'yearly_test_app'@'%';
```

当前账号支持本地开发机远程连接，并要求 TLS。权限限定各自的库，数据库名中的下划线在授权中已转义。DATABASE_URL 中填写对应账号和可信 CA 路径。若部署位置固定，可按实际来源进一步限定账号 Host。建表迁移所需 CREATE / ALTER / INDEX / DROP / REFERENCES 权限已经包括在各自库的授权内。

```bash
export APP_ENV=production
export PYTHONPATH="$PWD/backend"
# 本命令读取 .env.production 中的正式数据库账号。
.venv/bin/alembic -c backend/alembic.ini upgrade head
.venv/bin/python -m app.cli create-admin your-admin-name
```

也可手动导入 `deploy/schema-mysql57.sql`，之后执行 `alembic -c backend/alembic.ini stamp 0013`。然后运行 `./scripts/manage.sh production migrate` 同步后续迁移。两个入口任选其一。已有库执行该迁移命令后再启动新版后端。账户与日志迁移为 `0013`，历史文件夹和档案缺少创建人时由管理员管理，修改日志从升级后开始记录。所有表为 InnoDB / utf8mb4，ID 使用 BIGINT，时间为 DATETIME(3)，坐标为 DECIMAL，原始元数据为 JSON。模型没有 MySQL 8 专属 SQL。

## 3. 配置腾讯云 COS

按 [存储与元数据说明](storage-and-metadata.md#腾讯云-cos) 配置私有 COS 桶、网页 CORS 和上传签名域名。将密钥保存于服务器的环境文件。API 和媒体工作进程部署在与桶相同的腾讯云地域。

安装 `backend/requirements.txt`，执行对应环境的数据库迁移，再重启 API、预览和搜索等后台进程。原件写入标准存储，`generate-previews --watch` 生成 WebP 及压缩 MP4 预览。视频和 Live Photo 的 MP4 生成失败后，每隔一小时自动重试一次，直到成功。每次重试都校验原件完整性。WebP 预览的临时错误间隔 30 秒最多重试两次，完整性或格式校验失败时直接标记失败。可用 `generate-previews --retry-failed` 立即重新入队。已有站点切换时，COS 对象沿用数据库记录中的键。

## 4. 构建静态前端

账户昵称需要迁移 `0016`：先运行对应环境的 `migrate`，再更新后端和客户端。昵称为可选的 80 字符字段，旧账号默认为空，展示时回退到登录用户名；仅修改昵称不会撤销会话或分享。旧客户端未提交昵称时保留原昵称，显式传空字符串可清除。已有修改日志按操作账号当前的昵称/用户名展示，日志中的原始操作人快照仍保留。

```bash
cd frontend
npm ci
npm test
npm run build
cd ..
```

前端固定使用同源 `/api`，无需向前端注入数据库密码或 COS 永久密钥。更新应用时先构建到临时发布目录，再原子切换版本目录，避免用户加载到半份 dist。

## 5. 启动 systemd

```bash
sudo cp deploy/yearly.service deploy/yearly-previews.service /etc/systemd/system/
sudo cp deploy/yearly-cleanup.service deploy/yearly-cleanup.timer /etc/systemd/system/
sudo systemctl daemon-reload
sudo systemctl enable --now yearly.service yearly-previews.service yearly-cleanup.timer
sudo systemctl status yearly.service
```

单 worker 默认避免在小内存机器重复常驻 Python 进程，所有阻塞 SDK 与 SQL 调用由 FastAPI 同步路由线程池处理。任务状态与登录限制持久化在 MySQL，重启不会丢失已签发任务。按实际 CPU / 内存测量后再调整 worker。

服务仅监听 127.0.0.1。`--forwarded-allow-ips=127.0.0.1` 只信任本机 Nginx 的代理头。禁止将 8000 端口直接暴露公网。

`yearly-previews.service` 为历史和新上传的影像生成封面和压缩视频，按 SHA-256 复用预览。应用迁移 `0033_media_duplicates` 后重启 API 和该服务，服务会自动检测预览就绪的影像并保存进度。检测失败的影像隔一小时自动重试。`--retry-failed` 可立即重试检测和失败的预览。视频检测会把压缩预览暂存到本机并分段取样，部署前确认临时空间和 CPU 配额。

`imageio-ffmpeg` 提供独立 FFmpeg 可执行文件。无对应平台 wheel 时可安装系统 FFmpeg，通过 `IMAGEIO_FFMPEG_EXE=/绝对路径/ffmpeg` 指定。需包含 libx264、AAC、zscale、tonemap。工作进程同时只执行一项视频解码，转码使用两个编码线程。

```bash
# 一次性处理历史记录（与常驻进程二选一，同库只允许一个生成进程）
./scripts/manage.sh production generate-previews
# 重试失败任务前先停常驻进程
sudo systemctl stop yearly-previews.service
./scripts/manage.sh production generate-previews --retry-failed
sudo systemctl start yearly-previews.service
journalctl -u yearly-previews.service
```

## 6. 现有 Nginx 配置

iOS 的服务器传输模式使用 `MEDIA_TRANSFER_DIRECTORY`。systemd 单元共用 `/var/lib/yearly-media`。Docker 部署时，将同一个持久卷挂载给 API、视频预览和清理进程，设置 `MEDIA_TRANSFER_DIRECTORY` 为容器内的挂载路径，并让进程有读写权限。预览缓存默认上限为 8 GiB，可通过 `PREVIEW_CACHE_MAX_BYTES` 调整，超限时清理最久未访问的预览副本。更新 Nginx 时保留专门的 `/api/upload-parts/` 路由及其 64 MiB 请求上限，其余元数据接口继续使用 2 MiB 上限。

把 `deploy/nginx.conf` 合并到已有 Nginx 的 `http {}` 范围，替换站点域名、证书、静态根路径与 CSP 中的 COS / 自定义域名。`log_format` 和 `limit_req_zone` 属于 http 级别，不要放入 server 块。此文件供已有 Nginx 使用。

```bash
sudo nginx -t
sudo systemctl reload nginx
curl --fail https://yearly.example.com/api/health
```

证书可通过现有 ACME 流程签发和续期。启用 HTTPS 后再开放家庭账户。CSP 允许 hash-wasm 的 WebAssembly 和 Element Plus 的 inline style，不允许第三方分析脚本。分片 PUT 默认使用上文的服务器上传路由。

### 在已有 HTTPS 域名的子路径部署

例如部署到 `https://example.com/yearly/` 时，后端设置 `APP_BASE_PATH=/yearly`、`ALLOWED_ORIGIN=https://example.com`、`COOKIE_SECURE=true`。Origin 只包含协议、域名和可选端口。Cookie 作用路径会设置为 `/yearly/`。

在 `frontend/` 执行 `npm run build -- --base /yearly/`，将 dist 放在 `/opt/yearly/www/yearly/`。在主域名的 HTTPS server 块 include [子路径配置](../deploy/nginx-yearly-subpath.conf)，设置实际静态目录、上游端口和 COS 域名，并按主配置定义 `yearly_auth` 限速区。代理把 `/yearly/api/` 转为后端 `/api/`。验证 `https://example.com/yearly/api/health`，并将 `https://example.com` 加入私有 COS 的 CORS 精确来源以支持网页直传。

iPhone 的站点地址填完整 `https://example.com/yearly/`。同域的不同路径共享浏览器的同源权限，应只与受信任的站点内容共用域名。

### Docker 子路径站点的 API 切换

此流程针对已有发布记录的 `/opt/yearly-test`，与下方通用验收项配合使用。在服务器以 root 安装发布入口和过期任务的 systemd 覆盖配置。后者使每日任务通过当前 Nginx 配置找到 API，不固定容器名称。

```bash
install -m 755 deploy/yearly_api_release.py /usr/local/sbin/yearly-api-release
install -D -m 644 deploy/yearly-test-cleanup.conf /etc/systemd/system/yearly-test-cleanup.service.d/20-yearly-active-api.conf
systemctl daemon-reload
yearly-api-release cleanup --check
yearly-api-release prune
```

1. 完成数据库备份、必要迁移及业务验证。沿用现有镜像、只读根文件系统、host 网络和持久挂载，将新代码只读挂到 `/app/backend`。用 `docker create` 创建 `yearly-test-path-api-main-<提交前12位>`，设置完整的 `org.opencontainers.image.revision`、`--restart=no`，为 Uvicorn 选择独立的 `127.0.0.1` 端口。禁止和其他发布并发操作。
2. 在 `/opt/yearly-test/backend-releases/<目录>/` 放置 `backend/` 和 `api-candidate.json`。沿用现有候选记录字段 `sha`（40 位）、`container`、`old_container`（当前线上名称）、`port`（整数），保留数据库版本与备份位置。运行 `yearly-api-release activate <目录>`。同步网页时加 `--with-web`，先准备 `frontend-releases/<目录>/path/yearly/`。
3. 脚本在发布锁内启动候选，基于当前 Nginx 子配置切换，等待旧请求结束并验证入口。失败时恢复原路由，确认可用后移除失败候选。若配置被其他操作改变，先人工核对流量归属。成功写入 `release-receipt.json` 后才清理。清理失败时排查原因，再执行 `yearly-api-release prune` 预览、`yearly-api-release prune --apply` 重试，无需再次发布。
4. 核对公网页面、接口、实际功能、内存和 Swap。保留线上容器和沿 `old_container` 追溯的两个成功版本。回滚容器应为 `exited` 且 `restart=no`。回滚时核对两端契约、数据库迁移、挂载及配套网页，使用目标版本的代码重新准备候选并走同一入口。不要直接覆盖整份 Nginx 配置或还原数据库。

## 7. 发布检查

1. 浏览器登录，确认 Cookie 有 HttpOnly、Secure、SameSite=Strict。
2. 新增两个不同生日的孩子，上传一份共同照片。网络面板应显示 PUT 目标为 COS 域名，API 不出现文件二进制。
3. 核对两个孩子时间线及全部时间线数量，下载原件比较 SHA-256。
4. 测试大视频分片中断，刷新后重新选择同一原件恢复，旧分片应跳过。
5. HEIC / MOV 的本机兼容性、Live Photo 双文件、GPS 和拍摄时间需用实际设备原件复核。
6. 按备份文档执行一次恢复演练。

## 运维

- `journalctl -u yearly.service` 查看不含访问参数的服务日志。应用隐藏 SQL 参数，COS SDK 日志级别为 WARNING，错误接口不返回 COS SDK 原始签名 URL。
- `yearly-cleanup.timer` 每日清理过期授权、未完成分片及认证记录。原始对象始终保留。COS 生命周期另设“清理未完成分片”，不要给 originals 配置自动过期。
- 备份任务与恢复在维护窗口运行，停写后创建完整快照。系统导出包含家庭隐私，备份目录设为 700，文件 600，加密异地保存。
- 修改 SESSION_SECRET 会使所有已登录会话失效。密码修改会注销该账户所有会话。
- 首次真实部署前执行 `scripts/test.sh`，确认 Nginx / MySQL / COS 参数符合本机环境。仓库提供部署能力，本地开发验证不代表线上发布。
