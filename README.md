# 截图相册 · Screenshot Album

> 按来源 App 分类浏览手机截图的 Android 应用。**纯本地运行，不联网。**
>
> By [Orange Moon](https://github.com/zcyZycz)

[![License: MIT](https://img.shields.io/badge/License-MIT-yellow.svg)](LICENSE)
![Platform](https://img.shields.io/badge/Android-7.0%2B-green.svg)
![No Internet Permission](https://img.shields.io/badge/权限-无网络-blue.svg)

---

## 为什么做这个

系统相册只会把截图按时间堆在一起。微信、QQ、B站、微博的截图混成一团，找一张旧图要翻很久。

这个应用读取截图文件名里的包名，**按来源自动分组**，再按天分段浏览：

```
微信   →  2026-11-28（12 张） / 2026-11-27（8 张）
B站    →  2026-11-28（5 张）
QQ     →  2026-11-25（20 张）
其他   →  无法识别来源的截图
```

---

## 功能

- **按来源 App 分组**：依据截图文件名中的包名识别（`Screenshot_wechat_...`）
- **按天分段**：三列网格，顶部显示日期范围与页码
- **翻页交互**：左右滑动翻页、跳页，支持按日期范围筛选
- **大图浏览**：跟手拖拽翻页，松手吸附
- **批量管理**：多选、全选本页、移入回收站
- **回收站**：预览、恢复、彻底删除、一键清空
- **长按操作**：长按进入选择模式；大图长按可编辑或删除

---

## 下载安装

前往 [Releases](../../releases) 下载最新的 `ScreenshotAlbum-x.x.x.apk`，用文件管理器打开安装，允许「安装未知来源应用」。

| 项目 | 要求 |
|---|---|
| 系统版本 | Android 7.0（API 24）及以上 |
| CPU 架构 | 通用（安装包内无 native 库，arm64 / arm32 均可） |
| 存储 | 约 200 KB |

首次启动会引导开启「所有文件访问」权限，否则无法读取截图目录。

---

## 权限说明

| 权限 | 用途 |
|---|---|
| `MANAGE_EXTERNAL_STORAGE`（所有文件访问） | 读取 `DCIM/Screenshots`，写入回收站目录 |
| `READ_EXTERNAL_STORAGE` | 仅 Android 10 及以下需要 |

**本应用不申请 `INTERNET` 权限，因此在技术上无法联网。** 没有广告 SDK、没有统计 SDK、没有账号系统。

---

## 数据位置

| 用途 | 路径 |
|---|---|
| 读取截图 | `/sdcard/DCIM/Screenshots` |
| 备用查找 | `Pictures/Screenshots`、`DCIM/截屏` 等常见目录 |
| 回收站 | `/sdcard/Download/截图相册/回收站`（内含 `.nomedia`，系统相册不会扫描到） |

删除截图是**移动到回收站**，不是直接擦除；在回收站里「彻底删除」才会真正移除文件。

---

## 已知限制

- **分类依赖文件名**。部分机型（vivo、荣耀等）的截图文件名不含包名，这类截图只能归入「其他」
- 编辑后的图片若被系统另存到其他目录（如 `Pictures/`），应用不会收录
- 回收站内的文件不会被系统相册显示，但占用存储空间，需定期清理

---

## 从源码构建

### 环境要求

| 工具 | 版本 |
|---|---|
| JDK | 17（`javac`、`keytool`、`java`） |
| Android SDK build-tools | 34.0.0（`aapt2`、`d8`、`zipalign`、`apksigner`） |
| Android platform | android-34（`android.jar`） |

### 构建

```bash
export ANDROID_SDK=/path/to/android-sdk
export APP_DIR=$(pwd)/app
export KS=$HOME/.android/shotalbum.keystore
export KS_PASS=change-me

bash app/build.sh
```

脚本会依次完成：编译资源 → 链接资源 → 编译 Java → 转 dex → 对齐 → 签名。

`build.sh` 顶部的 `APP`、`BT`、`ANDROID_JAR` 三个路径需要按自己的 SDK 位置修改。

**签名密钥不在仓库内**，首次构建会自动用 `keytool` 生成一个（口令取 `KS_PASS`）。正式发布请使用自己的密钥，并妥善保管。

---

## 目录结构

```
.
├── README.md
├── LICENSE
├── .gitignore
├── app/                      源码
│   ├── AndroidManifest.xml
│   ├── build.sh              构建脚本
│   ├── BUILD-NOTES.txt
│   ├── res/                  资源（图标、字符串、样式）
│   └── src/com/dsh/screenshotalbum/
│       ├── MainActivity.java      主界面：分组、网格、翻页
│       ├── ShotViewer.java        大图查看器：拖拽、缩放、编辑
│       └── ShotProvider.java      FileProvider，供外部应用打开图片
└── dist/                     发布产物
    ├── ScreenshotAlbum-6.4.0.apk
    └── SHA256SUMS.txt
```

---

## 更新日志

### v6.4.0

- 按来源 App 分组、按天分段的三列网格
- 大图跟手拖拽翻页、松手吸附
- 多选、全选本页、移入回收站
- 回收站：预览 / 恢复 / 彻底删除 / 一键清空
- 日期范围筛选与跳页

---

## 许可

[MIT](LICENSE) © 2026 Orange Moon
