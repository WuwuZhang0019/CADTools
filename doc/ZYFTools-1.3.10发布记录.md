# CAD 工具 1.3.10 发布记录

日期：2026-11-09

状态：已发布，公网完整下载核验通过，原生 CAD 联调待验证

## 本次更新

- 关于窗口及菜单入口改为“下载更新”，读取服务器软件更新通道清单。
- 发现新版本后下载完整安装包，校验 SHA-256 后直接弹出安装器，下载期间显示状态窗口。
- 安装器支持在 CAD 运行期间写入独立版本目录，完成页提示方便时重启 CAD，下次启动加载新版。
- 关闭新版本主动提醒弹框，通过 AutomaticUpdateReminderEnabled 开关保留后续恢复能力。

## 安装包身份

- 版本为 1.3.10，程序集和文件版本为 1.3.10.0。
- 文件名为 zyf-cad-toolkit-1.3.10.exe。
- 大小为 12,594,544 字节。
- SHA-256 为 9f5c79e13dcc4c8f9982e86144185decd1e9625022ebafb8d5935a06f8e96286。
- 下载地址为 https://www.nextoken.top/software-updates/zyf-cad-toolkit/stable/packages/zyf-cad-toolkit-1.3.10.exe。

## 验证

- Release 构建通过，0 警告、0 错误。
- 24 份 LSP 严格 GB2312 检查通过，打包的 LSP 与源码逐字节一致。
- 隔离安装升级回归 7 项通过，证据目录为 G:/rust/CADTools/Zyf.autoCAD/obj/release-install-taf_fe4s。
- 网站生产构建和 TypeScript 检查通过，生成 40 个静态页面，首页与 CAD 工具页定向 ESLint 通过。
- 网站全量 ESLint 未通过，包含生成文件及已有社区模块问题，本次定向发布采用首页与 CAD 工具页及其依赖资源。
- 原生 AutoCAD 内下载窗口、真实提权安装与下次启动加载仍待实测。

## 部署证据

- 本地证据目录为 G:/rust/PDSD-website/dist/cad-release-1.3.10-20261109/。
- 服务器发布目录为 /home/pdsd/releases/cad-toolkit-1.3.10-20261109/。
- 定向发布核验 138 个文件，实际更新 19 个文件，版本清单最后写入。
- 旧文件备份为 /home/pdsd/backups/cad-toolkit-1.3.10-20261109/previous.tar.gz。

## 公网核验结果

- 首页、首页导航数据、CAD 工具页、两份版本清单、下载接口和安装包直链均为 HTTP 200，与本地发布输出逐字节一致。
- 下载接口与安装包直链均完整下载 12,594,544 字节，SHA-256 一致。
- 两份清单同步为 1.3.10、2026-11-09，发布历史共 19 条。
- 证据文件为发布证据目录下的 public-verification.json。
