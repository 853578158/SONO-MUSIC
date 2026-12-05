<div align="center">

# SONO MUSIC

</div>

<div align="center">

a common music player / 一款普通的音乐播放器

</div>



<img width="1920" height="1351" alt="5645655" src="https://github.com/user-attachments/assets/c541f63f-f916-42d8-ba9a-d0da73dbdbb7" />
<img width="1920" height="1050" alt="Frame 427319675" src="https://github.com/user-attachments/assets/05066297-08c7-4f0e-bf9b-274426aadec7" />
<img width="1920" height="1050" alt="image 417" src="https://github.com/user-attachments/assets/57a9e857-54b3-46e9-93be-8d0cdc7f8431" />
<img width="1920" height="541" alt="Frame 427319676" src="https://github.com/user-attachments/assets/3d313776-b282-4c63-86cd-de3cd126cb24" />
<img width="1920" height="1050" alt="image 410" src="https://github.com/user-attachments/assets/a6d66112-bdbd-411a-8225-a8cf6095ea4f" />
<img width="1920" height="526" alt="Frame 427319677" src="https://github.com/user-attachments/assets/dcd1ce02-1598-4f60-9e71-0a8f76300f8d" />

## 项目简介

SONO MUSIC 是一款 macOS 原生音乐播放器。支持本地音频、网易云、QQ音乐。

## 快速下载

**[下载 SONO MUSIC 1.12.8（23）预览版（DMG）](https://github.com/853578158/SONO-MUSIC/releases/download/v1.12.8-%2823%29/SONO-MUSIC-1.12.8-build23-preview-arm64.dmg)**

适用于搭载 Apple 芯片（M 系列）、运行 macOS 26.0 或更新版本的 Mac。安装播放器只需下载 DMG。此预览版未经 Apple 公证。
开发者可以获取其他版本见[发行列表](https://github.com/853578158/SONO-MUSIC/releases)。

## 应用内更新与恢复

从构建 20 开始，可在「设置 → 关于」检查并安装更新。使用构建 9 或更早版本时，请从官方发行页下载新版 DMG，手动替换一次应用。

检查或安装遇到问题时，请参阅[更新恢复](UpdateRecovery.txt)。

## 安装方式

1. 双击下载好的程序。
2. 将 **SONO MUSIC** 拖到「应用程序」文件夹，然后从访达打开它。
3. 在播放器中选择本地音乐文件夹，即可浏览和播放。

### 首次打开时提示「无法验证开发者」

预览版采用临时签名，未经 Apple 公证。如果出现此提示，请先确认安装包来自本仓库的发行页面，并用随附的 `SHA256SUMS.txt` 核对下载文件。确认信任后，可任选以下一种方式。

#### 方式一 · 在终端中操作

根据 `SONO MUSIC.app` 的实际位置，复制并运行对应的一条命令，然后从访达重新打开应用。

**应用位于「应用程序」文件夹**

```sh
xattr -d com.apple.quarantine "/Applications/SONO MUSIC.app"
```

**应用位于「下载」文件夹**

```sh
xattr -d com.apple.quarantine "$HOME/Downloads/SONO MUSIC.app"
```

#### 方式二 · 在系统设置中允许打开

1. 从「应用程序」尝试打开 **SONO MUSIC**，关闭提示框。
2. 打开「系统设置 → 隐私与安全性」，向下找到「安全性」。
3. 如果看到针对 **SONO MUSIC** 的「仍要打开」按钮，点按它并按系统提示确认。

如果 macOS 提示应用已损坏或含有恶意软件，请停止打开，并通过 Issues 反馈系统版本和提示原文。[提交反馈](https://github.com/853578158/SONO-MUSIC/issues) · [Apple 关于安全打开 Mac 应用的说明](https://support.apple.com/en-us/102445)


## 法律与免责声明

请使用你有权访问和播放的音乐、歌词及专辑封面。第三方内容的权利归各自权利人所有，在线功能的可用性取决于平台服务及你的账号权限。
本仓库及其源代码仅供个人学习、技术交流与非营利测试使用。

## 致谢

特别感谢以下开源项目：

- [chenmozhijin/LDDC](https://github.com/chenmozhijin/LDDC)
- [NeteaseCloudMusicApiEnhanced](https://github.com/NeteaseCloudMusicApiEnhanced/api-enhanced)
- [WXRIW/QQMusicDecoder](https://github.com/WXRIW/QQMusicDecoder)

- [AMLL TTML 逐字歌词库](https://github.com/amll-dev/amll-ttml-db) 

## 许可证

`GPL-3.0-only`
