# 余量 · YuLiang

一款适用于 Apple 芯片 Mac 的中文菜单栏磁盘工具，用 SwiftUI、AppKit 和 C 编写。菜单栏显示启动磁盘的可用空间，主窗口同时显示虚拟内存占用，便于判断空间下降是否与交换文件有关。

[下载最新正式版](https://github.com/maxjchuang/YuLiang/releases/latest)

## 安装

适用于 macOS 14 或更高版本的 Apple 芯片 Mac。下载正式版中的 arm64 ZIP，解压后将「余量.app」拖入「应用程序」。更新时先从菜单栏退出旧版本，再替换应用。

正式版采用本地临时签名，尚未经过 Apple 公证。如果系统限制打开下载的应用，可以用下方命令从源码构建。

## 使用

- 在菜单栏打开「余量」或重新体检。目录会并发扫描，先完成的项目先显示。点击一行可查看路径、影响和处理方式。
- 左栏可一键勾选空闲的可重建缓存。右栏列出至少 1 GB 的按需确认项。旧安装包和其他小项在下方折叠区。
- 清理前会重新检查目录、保护标记和可见进程的文件占用。检测到异常时跳过。已知源码目录、对话资料和应用本体只供查看。进程检查受系统权限和检查时机限制。
- 包管理器和模拟器使用对应的本机工具。缺少匹配工具、无法确认路径或不可用的设备时会跳过。安装包、过期插件及指定更新器旧备份移入废纸篓。
- 结果同时展示勾选体积和可用空间净变化。APFS 共享块、废纸篓和其他进程的写入都会影响净变化。
- 关闭窗口后菜单栏继续运行。每分钟检查一次，低于 25 GB、低于 10 GB 或近 15 分钟下降至少 5 GB 时提醒。在「体检记录」中可开启登录启动。

## 数据与更新

最近 60 次体检的时间、可用空间、项目路径及大小保存在本机的 ~/Library/Application Support/YuLiang/Checks.json。首次使用时可按需授予通知及文件夹访问权限。

应用每天向 GitHub 查询一次本仓库的最新正式版，也可通过菜单栏手动检查。查询使用公开的 Releases API，包含应用版本号。API 不可用时，应用读取 GitHub 正式发布页的跳转地址来核对版本。体检记录、文件清单及清理结果仅在本地处理。发现新版本后可打开发布页下载。

## 从源码构建

安装 Apple Command Line Tools 后，在终端运行以下命令。

~~~sh
git clone https://github.com/maxjchuang/YuLiang.git
cd YuLiang
zsh Source/build.sh
open 余量.app
~~~

构建脚本使用系统 Swift 编译器、Clang 和 codesign，生成 arm64 应用。部分清理功能依赖本机的 Homebrew、Go、npm、pip、Corepack 或 Xcode 环境。具体支持的路径见 [Catalog.swift](Source/Catalog.swift)，处理规则见 [Guard.swift](Source/Guard.swift)。
