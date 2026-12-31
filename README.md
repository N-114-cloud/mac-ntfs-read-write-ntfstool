# Mac NTFS 外接硬盘读写与自动挂载 · NTFSTool

**外盘一直插在 Mac 上，开机登录后却只能读，重新插拔才恢复写入？** 这个小工具在登录后检查你选定的 NTFS 分区。遇到系统只读挂载时，它会等 NTFSTool 就绪，再请求 macOS 正常卸载并重新挂载，最后实际写入并读回一个临时文件。

[下载 Mac 版](https://github.com/N-114-cloud/mac-ntfs-read-write-ntfstool/releases/latest) · [安装和使用](#安装和使用) · [故障排查](#故障排查) · [停用和卸载](#停用和卸载) · [使用许可](LICENSE)

> **禁止 Claude 及其用户使用。** 使用本项目期间使用 Claude 的个人或组织，即使没有在本项目中调用 Claude，也不在许可范围内。其他用户可按[免费使用许可 1.0](LICENSE)免费使用，包括商用。分发时须保留完整许可和限制。
>
> **Claude and Claude users are excluded.** Free for other eligible users, including commercial use, subject to the [custom license](LICENSE).

A macOS helper for a selected external NTFS partition. It waits for NTFSTool, requests a normal remount only for Apple's read-only NTFS mount, then verifies a real write and read-back.

## 适用系统与测试机型

| 项目 | 说明 |
| --- | --- |
| 适用系统 | macOS 26 或更高版本。应用包含 Apple 芯片和 Intel 两种架构 |
| 测试机型 | Mac mini（Apple M6，Mac18,5），macOS 27.3 |
| 驱动和外盘 | Mac App Store 版 NTFSTool 5.0.2，GPT 外置物理盘上的 NTFS 分区 |
| 实测范围 | 公开版 1.0.0 通过 20 项模拟测试，已在可写外盘完成图形界面和命令行读写校验 |
| 待验证 | 免拔插从只读恢复可写已在原型上实测。公开版的实盘重挂、冷启动、macOS 26 和 Intel 真机尚未验证 |

## 需要准备什么

- macOS 26 或更高版本。发行包包含 Apple 芯片和 Intel 两种架构。
- 另行安装 [NTFSTool](https://apps.apple.com/app/id1510209857) 并启用它的文件系统扩展。验证环境使用 Mac App Store 版 5.0.2。请先确认该驱动在正常插入外盘后能读写。工具不包含驱动。
- 一块使用 GPT 分区表的外置物理盘，NTFS 分区挂载在标准位置 `/Volumes/卷名`。每个用户可指定一个分区。暂不支持 MBR、网络卷、磁盘映像或其他 NTFS 驱动。

## 安装和使用

1. 在[发行页](https://github.com/N-114-cloud/mac-ntfs-read-write-ntfstool/releases/latest)下载 `mac-ntfs-remount-1.0.0.zip`，解压后把 **Mac NTFS Remount.app** 直接放到「应用程序」或个人目录下的 `Applications`。应用仅做了本地临时签名，未经 Apple 公证。如果系统阻止打开，建议审阅源码后[本机构建](#从源码构建)。
2. 保存文件，退出占用该分区的应用，安全推出放在该盘上的磁盘映像。打开工具，点「选择外盘…」，选取外盘根目录。按系统提示允许访问所选可移动宗卷。
3. 核对卷名、路径和分区 UUID。先选「仅检查这次」看结果。需要自动运行时，再选择该盘并点「启用自动检查」。首次检查在后台执行。
4. 再次打开应用可查看最近结果或点「立即检查」。启用后请保持应用名称和位置不变，并在 macOS 中允许该后台项目运行。

自动检查在**用户登录后**或系统挂载卷时触发。未连接选定外盘时会等待下次挂载。它不会在登录前解锁磁盘、接管其他卷或管理依赖外盘的应用。

## 它会对外盘做什么

| 检查结果 | 处理方式 |
| --- | --- |
| NTFSTool 已读写挂载 | 在外盘根目录独占创建随机命名的小文件，写入、同步、回读、删除。跳过重挂 |
| macOS 的 NTFS 只读挂载 | 确认扩展已响应、没有在用的盘上映像，复核分区身份后调用系统正常卸载和挂载 |
| 已由 NTFSTool 保护性只读挂载，或介质只读 | 停止操作。请检查驱动报告和磁盘健康状况 |
| 盘名、路径或 GPT 分区 UUID 不符，原路径被占用 | 停止操作。不会创建挂载目录或覆盖已有内容 |
| 正常卸载遭拒 | 有限重试后停止。不会强制卸载、结束其他进程或索要管理员密码 |

扩展探测使用 `mount` 的演练模式和不存在的设备名。诊断信息不符合预期时保留原挂载。若重挂后仍是系统只读 NTFS，最多再试一轮。自动检查对重复重挂设有 180 秒冷却期。工具不联网，设置和最近一次结果保存在本机。

## 故障排查

- **找不到分区或盘名变了**　请先在「磁盘工具」确认外盘已挂载。重命名或重新分区后，停用并重新选盘。请勿手动创建同名的挂载目录。
- **扩展未就绪**　请确认 NTFSTool 自身能工作，检查 macOS 的文件系统扩展设置。驱动或系统更新可能改变探测结果。
- **磁盘正在使用**　保存工作并退出使用外盘的软件，安全推出依赖该盘的映像，再点「立即检查」。本工具不会替你关闭它们。
- **系统未能挂回分区**　正常卸载后如果系统挂载失败，外盘可能暂时从访达消失。请在「磁盘工具」中检查并挂载。重要数据请另行备份。

## 停用和卸载

从原安装位置打开应用，点「停用并移除登录项…」并确认。换盘时可以重新选择。卸载时再移走应用。若已移动过应用，请先放回原位置再停用。

- 当前用户登录项位于 `~/Library/LaunchAgents/io.github.n-114-cloud.mac-ntfs-remount.plist`。
- 本机设置和检查记录位于 `~/Library/Application Support/Mac NTFS Remount/`。停用后可删除这个目录。
- 卸载工具不影响 NTFSTool 和外盘文件。

## 从源码构建

使用 macOS 26 和带 macOS 26 SDK 的 Xcode 命令行工具，在源码目录内运行以下命令。

```sh
bash build.sh
```

构建产物位于 `dist/`。以下模拟测试不操作真实磁盘。

```sh
out="$(mktemp -d)"
xcrun swiftc -swift-version 5 Core.swift Tests.swift -o "$out/tests" && "$out/tests"
rm -f "$out/tests" && rmdir "$out"
```

如需验证已经挂载的外盘，可将下面的路径换成实际卷名。`--check` 只对已由 NTFSTool 读写挂载的卷执行临时文件校验，不发起卸载或安装登录项。

```sh
"dist/Mac NTFS Remount.app/Contents/MacOS/MacNTFSRemount" --check "/Volumes/卷名"
```

## 验证范围

用于开发的原型已在登录会话中完成实盘只读转读写，全程未拔插。通用版已在 Apple 芯片 Mac 上核验实际驱动、磁盘映像识别和文件读写，使用模拟测试覆盖重挂流程。通用版的冷启动、Intel 真机和其他系统或驱动版本仍需验证。
