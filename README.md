<div align="center">
  <img src="docs/images/logo.png" width="112" height="112" alt="Anything Logo" />
  <h1>Anything</h1>
  <p><strong>专为 macOS 打造的纯本地极速文件与内容搜索工具，100% 独立于 Spotlight</strong></p>

  <p>
    <img src="https://img.shields.io/badge/macOS-14.0%2B-007AFF?style=flat-square&logo=apple&logoColor=white" alt="macOS 14.0+" />
    <img src="https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white" alt="Swift 6.0" />
    <img src="https://img.shields.io/badge/Version-1.0.0-16A34A?style=flat-square" alt="Version 1.0.0" />
    <img src="https://img.shields.io/badge/Spotlight-Zero%20Dependency-1E293B?style=flat-square" alt="Zero Spotlight" />
  </p>
</div>

---

## 核心特性

- **纯本地自研索引，零 Spotlight 依赖**
  完全不依赖 `mdfind`、`NSMetadataQuery`、`CoreSpotlight` 等系统 Spotlight 接口（内置静态检查脚本保障零依赖）。首次启动默认空索引范围，仅索引您主动授权的本地目录及 `~/Library/CloudStorage` 云盘目录。
- **紧凑内存结构与 FSEvents 实时增量同步**
  底层采用连续 UTF-8 Arena 内存模型（`CompactFolderIndex`）大幅压缩内存占用，结合本地快照持久化和 `FSEvents` 实时监听，文件增删改自动按批次增量同步，无需频繁全量重建。
- **中文拼音首字母、全拼与中英混合匹配**
  多级评分引擎自动按 **精确文件名 > 前缀 > 子串（词边界加权）> 拼音首字母（支持中英混合）> 拼音全拼 > 紧凑子序列 > 路径片段** 排序，超过 1,024 条目自动启用多核并行评分。
- **Frecency 频率与时间衰减加权**
  记录本地文件打开频次与最近使用时间（14 天半衰期指数衰减），您最常打开的文档与代码文件会自动靠前呈现。
- **正文内容直扫（含 PDFKit 文本提取）**
  一键开启文件内容搜索，支持纯文本、Markdown、JSON、主流编程语言源码以及 **PDF 文档**（基于 `PDFKit` 提取文本并定位命中页码），并发直扫返回命中行号/页码与上下文片段；自动跳过未下载的云端 `dataless` 文件，避免触发误下载。
- **目录路径浏览与 Tab 补全**
  在搜索栏直接输入 `/` 或 `~` 开头的路径即可实时浏览目录，支持继续输入关键词或拼音过滤、按 `Tab` 补全路径、输入 `~/.` 快速查看隐藏文件。
- **原生双栏详情预览与 QuickLook**
  支持 **单栏（680×480）** 与 **双栏（880×540）** 布局随时切换；双栏右侧实时展示缩略图、文件属性与命中片段，支持原生 `QuickLook` 浮动预览，以及打开、在访达中显示、复制路径、隔空投送（AirDrop）、移到废纸篓、显示简介、窗口置顶（Pin）等完整原生操作。
- **轻量化菜单栏常驻与细腻外观定制**
  纯菜单栏常驻（`LSUIElement`，不占 Dock 栏），支持浅色 / 深色 / 跟随系统三种主题、蓝 / 灰 / 紫三种主题色，并支持白天与黑夜独立调节磨砂面板透明度与外描边粗细。

---

## 界面展示

### 深色主题 · 双栏预览与拼音首字母检索

输入中文拼音首字母（如 `jgsj`）毫秒级命中「架构设计」相关文档，右侧实时展示文件图标、路径与元数据详情。

<div align="center">
  <img src="docs/images/search-panel-dark.png" width="880" alt="深色主题双栏拼音首字母检索" />
</div>

### 浅色主题 · 正文内容直扫（源码 / Markdown / PDF）

开启搜索栏右侧「搜文件内容」开关，并发直扫文本、代码与 PDF 正文，精准标注命中行号、PDF 页码与上下文片段。

<div align="center">
  <img src="docs/images/search-panel-light.png" width="880" alt="浅色主题正文内容直扫" />
</div>

### 偏好设置与菜单栏常驻弹窗

<table>
  <tr>
    <td width="64%" align="center">
      <img src="docs/images/settings-window.png" alt="偏好设置窗口" />
      <br />
      <sub><strong>偏好设置</strong>：全局快捷键录制、快捷筛选后缀、外观质感、索引目录与三维度排除规则</sub>
    </td>
    <td width="36%" align="center">
      <img src="docs/images/menubar-popover.png" alt="菜单栏状态弹窗" />
      <br />
      <sub><strong>菜单栏弹窗</strong>：实时查看已索引条目与目录数，快速呼出或重建索引</sub>
    </td>
  </tr>
</table>

---

## 搜索技巧与语法速查

| 场景 | 示例输入 | 说明 |
| --- | --- | --- |
| **多关键词组合** | `search engine` | 空格分词，默认按 AND 逻辑同时匹配所有关键词 |
| **拼音首字母 / 全拼** | `jgsj` / `jiagousheji` | 自动匹配中文文件名，支持中英混合输入（如 `xmxqwdv2`） |
| **内联扩展名过滤** | `ext:swift,md` 或 `设计 ext:pdf` | 仅筛选指定后缀，多个后缀用英文逗号分隔，也可配合顶部快捷后缀栏点击筛选 |
| **目录路径浏览** | `/Applications/` 或 `~/Documents/` | 以 `/` 或 `~` 开头直接浏览目录，支持继续输入关键字过滤，按 `Tab` 自动补全 |
| **快速查看隐藏项** | `~/.` 或点击工具栏眼睛图标 | 路径末尾输入 `/.` 立即显示隐藏条目，或全局切换显示隐藏文件 |
| **正文内容直扫** | 开启工具栏 `搜文件内容` 按钮后输入关键词 | 支持纯文本、代码、Markdown、JSON、PDF（单文件上限 10 MB，自动兼容 UTF-8 / GB18030） |
| **类型筛选与排序** | 顶部 `全部 / 文件夹 / 文件` 与右侧排序菜单 | 支持按 **相关度 / 最近修改 / 文件大小** 排序，并可勾选 **文件夹置顶** |

---

## 快捷键速查

| 快捷键 | 作用 |
| --- | --- |
| `⌥ Space` | 全局呼出 / 收起搜索面板（可在「偏好设置 → 常规」中自定义） |
| `↑` / `↓` | 上下切换选中结果（在 QuickLook 预览开启时同样生效） |
| `↵` | 打开当前选中文件或文件夹 |
| `⌘ ↵` | 在访达（Finder）中显示当前选中项 |
| `Space` / `⌘ Y` | 开启或关闭原生 QuickLook 快速预览（输入焦点未选中文本且处于非连续输入状态时按 `Space` 或随时按 `⌘ Y`） |
| `⌘ C` | 复制当前选中项的完整路径（输入框有选中文本时优先复制所选文本） |
| `Tab` | 路径浏览模式下自动补全当前选中项路径 |
| `Esc` | 关闭预览 / 收起搜索面板（窗口已置顶时清空当前搜索词） |

---

## 源码构建、安装与测试

### 环境要求

- **操作系统**：macOS 14.0 (Sonoma) 及以上
- **工具链**：Xcode 16+ / Swift 6.0

### 1. 构建并打包 `.app`

```bash
# 仅构建到仓库根目录 ./Anything.app
./scripts/build-app.sh

# 构建并同步安装到 /Applications/Anything.app
./scripts/build-app.sh --install
```

> **签名证书说明**：未指定证书时 `build-app.sh` 默认执行 Ad-Hoc 签名，可直接用于本地构建体验；如需使用本机固定代码签名证书，可通过环境变量 `ANYTHING_SIGN_IDENTITY` 或项目根目录未入库的 `.signing-identity` 文件指定：
> ```bash
> ANYTHING_SIGN_IDENTITY="Your Local Code Signing Certificate" ./scripts/build-app.sh --install
> ```

### 2. 运行单元测试与性能基准测试

```bash
swift test
```

### 3. 运行无 Spotlight 静态检查

```bash
./scripts/check-no-spotlight.sh
```

### 4. 运行黑盒 E2E 四层验收测试

E2E 套件在隔离临时环境中运行（通过 `ANYTHING_SETTINGS_PATH` / `ANYTHING_INDEX_SNAPSHOT_PATH` 隔离，不会影响本机已有配置）：

```bash
# 运行全部 4 个 Tier（Feature / Boundary / Combination / Scenario）
./E2E/run_e2e.sh

# 或仅运行指定 Tier
./E2E/run_e2e.sh --tier 1 --verbose
```

---

## 项目结构

```text
Anything/
├── Sources/
│   ├── Anything/           # 应用入口、菜单栏常驻与窗口生命周期协调
│   ├── AnythingCore/       # 自研紧凑索引、FSEvents 监听、拼音与评分引擎、PDFKit/正文直扫、Frecency 持久化
│   └── AnythingUI/         # SwiftUI + AppKit 磨砂浮窗、双栏预览、QuickLook、Carbon 全局快捷键与偏好设置
├── Tests/                  # AnythingCoreTests / AnythingUITests / AnythingBenchmarkTests
├── E2E/                    # 独立黑盒四层端到端验收测试套件
├── Packaging/              # Info.plist、应用图标生成脚本与 .icns 资源
├── scripts/                # build-app.sh 打包签名脚本与 check-no-spotlight.sh 静态校验
└── docs/images/            # README 展示截图与 Logo 资源
```

---

## 开源与隐私说明

- **100% 本地运行**：无任何遥测、无云端上传、不扫描未主动添加的目录。
- **排除规则开箱即用**：内置一键排除 `.git`、`node_modules`、`.build`、`DerivedData`、`.venv`、`__pycache__`、`target`、`dist`、`Pods` 等常见构建与缓存目录。
