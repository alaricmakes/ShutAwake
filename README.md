<p align="center"><img src="screenshot.jpg" width="900" alt="ShutAwake panel in the macOS menu bar, with the keep-awake switch, system status and screen timers"></p>

# ShutAwake

**English** | [中文](#中文)

A small macOS menu bar app that keeps your MacBook awake with the lid closed, and lets it sleep again before it gets too hot or runs low on battery.

For example, when a long AI task is running, you can close the lid and carry your MacBook with you while it keeps working.

Available in six languages: English, 简体中文, 繁體中文, Español, 日本語 and 한국어.

## Features

- **Keep awake when closed.** One switch. The menu bar icon is orange with light in the gap while it is on, and plain while it is off.
- **Auto-protection.** While the switch is on, ShutAwake turns it off by itself if the battery is low (only when unplugged) or the temperature stays high for a full minute. Defaults are 20% and 85 °C. Sliders adjust them from 10–50% and 50–95 °C. Turn this on in the panel first.
- **System status.** Hottest chip sensor, fan speed, system power, memory, and the five apps using the most memory.
- **Screen timers.** When the screen saver starts and when the display turns off.
- **Language setting.** Follows your system language, or pick one in the panel.

## Before you use it

- **Do not put a running Mac in a bag.** It keeps using power and heating up. Turn the switch off first, and do not rely on Auto-protection alone.
- Auto-protection only works while ShutAwake is running. The keep-awake setting belongs to macOS and stays on after you quit.
- So far it has been used and tested on a single MacBook Pro, including going to sleep with the lid already closed. Temperature, fan and power readings use undocumented Apple interfaces and may be missing on other models or future macOS versions.

## Requirements

A Mac with Apple silicon and macOS 14 or later.

## Install

**Download.** Get the zip from [Releases](../../releases), unzip it, and drag ShutAwake to Applications.

ShutAwake is not notarized by Apple, so macOS blocks it the first time. Try to open it once, then go to System Settings > Privacy & Security, scroll down, and click Open Anyway.

**Or build it yourself.** You need Apple's command line tools (`xcode-select --install`). In the source folder, run:

    zsh build.sh

This builds the app, installs it in Applications and opens it. The output is saved in `build.log`.

## What it changes on your Mac

| Action | What runs |
|---|---|
| Keep awake when closed | `pmset -a disablesleep 1` (`0` when off) |
| Turn display off | `pmset -b displaysleep` / `pmset -c displaysleep` |
| Start screen saver | the current user's `idleTime` screen saver setting |
| Turn on Auto-protection | adds `/etc/sudoers.d/shutawake` |

Nobody can touch the fingerprint sensor while the lid is closed, so Auto-protection needs a rule that works without a password. The rule lets the current user run **exactly one command**, the one that restores normal sleep:

    /usr/bin/pmset -a disablesleep 0

Turning the switch on still needs Touch ID or your password. The rule is added only when you turn on Auto-protection, and removed when you turn it off.

ShutAwake does not connect to the internet and collects no data.

## Uninstall

1. In the panel, turn off the main switch, Auto-protection and Open at login.
2. Quit ShutAwake and delete it from Applications.

If you already deleted the app, run these two lines in Terminal:

    sudo pmset -a disablesleep 0
    sudo rm -f /etc/sudoers.d/shutawake

## Translations

The texts are in `Strings/`, one JSON file per language. Corrections are welcome.

## License

[MIT](LICENSE). Provided as is, without warranty.

---

# 中文

ShutAwake（中文名：防休眠开关）是一个 macOS 菜单栏小工具：合上盖子也不休眠，并在过热或电量低时自动恢复正常休眠。

比如跑耗时很长的 AI 任务时，可以合上盖子、带着电脑走动，任务继续跑。

界面支持六种语言：English、简体中文、繁體中文、Español、日本語、한국어。

## 功能

- **合盖不休眠**：一个开关。打开时菜单栏图标是橙色、缝里透光，关闭时是没有亮光的单色图标。
- **自动保护**：打开期间，如果电量过低（只在没接电源时检查），或温度连续 1 分钟过高，就自动关闭合盖不休眠。默认是 20% 和 85 °C，可以用滑块在 10–50% 和 50–95 °C 之间调整。这项保护需要先在面板里打开。
- **系统状态**：最高芯片温度、风扇转速、整机功耗、内存，以及最占内存的 5 个应用。
- **屏幕时间**：设置多久启动屏幕保护、多久关闭显示器。
- **语言设置**：默认跟随系统，也可以在面板里自己选。

## 使用前请注意

- **不要让正在运行的电脑合着盖子放进包里**，会持续耗电和发热。请先手动关掉开关，不要只依赖自动保护。
- 自动保护只在 ShutAwake 运行时有效。合盖不休眠是系统设置，退出后仍然生效。
- 目前只在一台 MacBook Pro 上用过和测试过，包括盖子已经合上时能否睡下去。温度、风扇和功耗使用了苹果未公开的接口，在别的机型或新系统上可能读不到。

## 系统要求

苹果芯片的 Mac，macOS 14 或更新版本。

## 安装

**下载成品**：在 [Releases](../../releases) 下载 zip，解压后把 ShutAwake 拖进「应用程序」。

ShutAwake 没有经过苹果公证，第一次打开会被拦住。请先尝试打开一次，再到“系统设置 > 隐私与安全性”，在页面下方点“仍要打开”。

**或者自己编译**：需要苹果命令行工具（`xcode-select --install`）。在源码文件夹里运行：

    zsh build.sh

它会编译、安装到「应用程序」并打开，过程记录在 `build.log`。

## 它会改动系统的哪些地方

| 操作 | 实际执行 |
|---|---|
| 合盖不休眠 | `pmset -a disablesleep 1`，关闭时为 `0` |
| 关闭显示器 | `pmset -b displaysleep` / `pmset -c displaysleep` |
| 启动屏幕保护 | 当前用户的屏保设置 `idleTime` |
| 打开自动保护 | 新增 `/etc/sudoers.d/shutawake` |

合着盖子时没有人能按指纹，所以自动保护需要一条免密规则。它只允许当前用户免密执行**恢复正常休眠这一条命令**：

    /usr/bin/pmset -a disablesleep 0

打开合盖不休眠仍然需要指纹或密码。这条规则在打开自动保护时才添加，关掉时会删除。

ShutAwake 不联网，不收集任何数据。

## 卸载

1. 在面板里关掉合盖不休眠、自动保护和开机时启动。
2. 退出 ShutAwake，再从「应用程序」里删除。

如果已经直接删掉了 app，在终端运行这两行：

    sudo pmset -a disablesleep 0
    sudo rm -f /etc/sudoers.d/shutawake

## 翻译

文案在 `Strings/` 文件夹里，每种语言一个 JSON 文件，欢迎指正。

## 许可证

[MIT](LICENSE)。按现状提供，不作任何担保。
