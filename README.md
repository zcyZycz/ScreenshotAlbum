# 截图相册（Screenshot Album）

按来源应用分类整理 Android 手机截图的开源离线相册，包名为 `com.dsh.screenshotalbum`，基于 Flutter 与 `prism_ui` 构建。

[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-blue.svg)](LICENSE)
![Platform](https://img.shields.io/badge/Android-7.0%2B-green.svg)
![Flutter](https://img.shields.io/badge/Flutter-prism__ui-black.svg)
![Offline](https://img.shields.io/badge/权限-无网络-blue.svg)

本文档面向两类读者。前三节面向评估或使用应用的 Android 用户，后四节面向从源码构建、定制主题或参与维护的开发者。

## 项目定位与设计约束

本应用解析截图文件名中的应用包名，将图片按来源应用归类，并在应用内按日期分段展示。删除操作将文件移入带有 `.nomedia` 的回收站目录，防止系统相册重复收录。

- 不声明 `INTERNET` 权限，不含广告、遥测或联网请求。
- 全应用锁定竖屏显示，不设底部导航栏，不使用加载转圈指示器。
- 全页面适配浅色与深色模式下的 Android Edge-to-Edge 透明系统手势导航条。

## 页面与交互

### 首页（来源列表）

- 展示「全部来源」「回收站」以及各来源应用与其截图数量。
- 通过 Android `PackageManager` 解析应用名称与应用图标，并将光栅化后的图标缓存在本地磁盘。
- 顶栏提供应用名称模糊搜索（支持中英文、空格容错与拼音匹配，命中字符粗体高亮）与排序切换。
- 排序支持按修改时间从新到旧，以及按名称从 A 至 Z 排列（数字、符号与其他字符统一归入末尾 `#`）。
- 侧边快速滚动条按当前排序显示精确到日的日期段（当年省略年份，跨年保留年份），或显示与排序键一致的 A 至 Z 与 `#` 索引；搜索过滤态显示匹配应用数量。

### 网格页

- 以三列网格按天分段无限滚动，普通态右上角提供时间范围筛选，筛选生效时在列表顶部显示可清除的日期标签。
- 时间范围筛选弹窗采用滚轮选择；点击居中数字后切换为键盘输入状态。
- 长按任意图片进入多选态，支持拖动连续勾选；多选态左上角显示关闭与已选计数，右上角横排「全选」与「移入回收站」。
- 删除或撤回时，底层网格通过视口级 FLIP 动画重排。
- 通过原生 `FileObserver`、`ContentObserver` 以及应用回到前台时的增量比对自动同步新增截图。
- 侧边滚动条基于确定性前缀和高度表计算滚动总长，气泡实时显示视口阅读锚点对应的日期段（当年为月日，跨年为年月日）。

### 横向卡片流

- 从普通来源网格点击图片进入卡片流，背景以高斯模糊实时显示底层网格。
- 卡片按原图纵横比呈现，左右边缘透出相邻卡片；支持左右滑动切换、上滑移入回收站与带降落动画的连续撤回。
- 遇到超长截图时，卡片按原比例缩小，撤回按钮平滑下移避让。
- 顶栏左侧返回网格并显示当前日期，右上角提供外部图片编辑入口，底部居中显示来源名称与浏览进度。
- 支持下拉、斜向拖拽或双指捏合返回网格页；点击当前卡片或双指放大进入单大图全屏查看器。

### 单大图全屏查看器

- 支持左右滑动翻页、双指缩放与惯性平移；轻点屏幕显隐顶部液态玻璃栏（返回、页码与日期、编辑、删除）。
- 双击按图片比例缩放。长图放大至铺满屏宽，宽图放大至铺满屏高，再次双击恢复适应屏幕。
- 在查看器内连续删除时，界面停留在查看器并顺延显示下一张，直至手动返回或无剩余图片。
- 在适应屏幕（1×）状态下支持拖拽或双指捏合返回上一级（普通来源返回横向卡片流，回收站返回回收站网格）。

### 回收站

- 回收站位于独立目录并自动维护 `.nomedia`，防止系统相册索引已删除截图。
- 点击回收站网格中的图片直接进入单大图全屏查看器。
- 普通态右上角横排「全部恢复」与「清空」，多选态横排「全选」「恢复」与「彻底删除」。
- 「清空」「彻底删除」以及「全部恢复」均需二次确认。
- 恢复时若目标目录已存在同名文件，程序自动追加数字后缀（例如 `_1`、`_2`），避免覆盖原有截图。

## 权限与数据目录

| 权限或组件 | 用途 |
| --- | --- |
| `MANAGE_EXTERNAL_STORAGE` | 在 Android 11 及以上版本读写截图目录、移动文件并维护回收站 `.nomedia`。 |
| `READ_EXTERNAL_STORAGE`（`maxSdkVersion=32`） | 在 Android 7.0 至 12 读取外部存储。 |
| `WRITE_EXTERNAL_STORAGE`（`maxSdkVersion=29`） | 在 Android 7.0 至 10 移动与恢复截图文件。 |
| `ShotProvider`（`com.dsh.screenshotalbum.files`） | 设置 `exported=false` 与 `grantUriPermissions=true`，通过 `content://` 授权外部编辑器读取图片并拦截路径穿越。 |
| `<queries>` 声明 | 查询可启动应用图标，以及发现外部图片查看或编辑应用。 |

| 数据目录 | 默认路径 |
| --- | --- |
| 截图来源 | `/sdcard/DCIM/Screenshots`（目录为空时回退探测 `Pictures/Screenshots` 或 `DCIM/截屏` 等常见目录） |
| 回收站 | `/sdcard/Download/截图相册/回收站` |

## 主题配置

应用默认采用 `LiquidGlassQuality.ultra` 与 `ColorStyle.monochrome`，跟随系统浅色或深色模式，界面内不设设置页。开发者可在入口调用 `ScreenshotAlbumApp` 时传入 [`AlbumThemeConfig`](lib/theme/album_theme_config.dart) 覆盖主题参数。

```dart
runApp(
	const ScreenshotAlbumApp(
		themeConfig: AlbumThemeConfig(
			liquidGlass: LiquidGlassQuality.ultra,
			colorStyle: ColorStyle.monochrome,
			seedColor: Color(0xFF808080),
			themeMode: ThemeMode.system,
		),
	),
);
```

## 源码构建与验证

环境要求如下。

- Flutter SDK（Dart `>=3.10.0 <4.0.0`）
- JDK 17
- Android SDK（`minSdk 24`，`targetSdk 34`）

获取依赖并运行完整验证套件。

```bash
flutter pub get
dart run tool/repo_guard.dart
flutter analyze --no-version-check --suppress-analytics
flutter test --no-version-check --suppress-analytics -j 2
```

构建 Release 安装包。仅构建 `arm64-v8a` 分包时执行第一条命令，输出位于 `build/app/outputs/flutter-apk/app-arm64-v8a-release.apk`。构建通用包时执行第二条命令，输出位于 `build/app/outputs/flutter-apk/app-release.apk`。

```bash
flutter build apk --release --split-per-abi --target-platform android-arm64
flutter build apk --release
```

## 仓库目录结构

以下结构对应 v7.0.0 提交时的仓库布局。

```text
.
├── .github/workflows/ci.yml        CI 校验流程
├── AGENTS.md                       仓库约束与校验说明
├── LICENSE                         GNU General Public License v3.0
├── NOTICE                          原 MIT 项目与 prism_ui 版权声明
├── pubspec.yaml                    Flutter 依赖与版本配置（7.0.0+60）
├── android/
│   └── app/src/main/
│       ├── AndroidManifest.xml     权限、queries、竖屏锁定与组件声明
│       ├── java/com/dsh/screenshotalbum/ShotProvider.java
│       └── kotlin/com/dsh/screenshotalbum/
│           ├── MainActivity.kt     MethodChannel、EventChannel 与 Edge-to-Edge 桥接
│           ├── AppIconStore.kt     应用图标光栅化与磁盘缓存
│           └── ThumbnailStore.kt   缩略图解码与磁盘缓存
├── lib/
│   ├── main.dart                   Edge-to-Edge、竖屏锁定与主题入口
│   ├── app.dart                    PrismApp、权限引导与导航协调
│   ├── bench_main.dart             性能基准入口
│   ├── bench/                      基准采样探针
│   ├── domain/                     基于 dart:io 的扫描、分组、筛选、回收站、快照、搜索与排序
│   ├── l10n/                       中文界面文案
│   ├── theme/                      AlbumThemeConfig 定义
│   └── ui/                         首页、网格、卡片流、查看器、回收站、日期弹窗与滚动原语
├── test/
│   ├── domain/                     领域契约、搜索与排序单元测试
│   ├── tool/                       repo_guard 规则夹具测试
│   └── widgets/                    空间布局、滚动条不变量、手势缩放与动画连续性测试
└── tool/
    └── repo_guard.dart             仓库静态规范检查脚本
```

## 开源许可

本项目自 v7.0.0 起采用 [GNU General Public License v3.0](LICENSE)，原因是其核心界面库 [`prism_ui`](https://github.com/chen08209/prism_ui) 使用 GPL-3.0 许可。原 Java 实现（v6.4.0，MIT，Orange Moon）及 `prism_ui` 内置第三方组件的版权声明见 [NOTICE](NOTICE)。
