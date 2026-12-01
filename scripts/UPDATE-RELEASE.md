# SONO MUSIC 预览更新发布

使用 Sparkle 2.10.1 的官方发行包。解包目录包含 Sparkle.framework 和 bin。首次发版前为对应发布渠道运行 `bin/generate_keys --account <渠道>`。私钥保存在钥匙串，构建使用 `bin/generate_keys --account <渠道> -p` 的公开结果。

用以下环境变量运行 `zsh scripts/build.sh --candidate`。

| 变量 | 用途 |
|---|---|
| `SONO_SPARKLE_DIR` | 官方发行包解压目录的绝对路径 |
| `SONO_UPDATE_BUILD` | 大于 9 的递增整数 |
| `SONO_UPDATE_FEED` | 固定 HTTPS 更新清单地址 |
| `SONO_UPDATE_PUBLIC_KEY` | 对应渠道的公开密钥 |
| `SONO_UPDATE_TEST` | 设置为 1 时使用隔离的应用标识和资料库，允许 localhost |

运行 `python3 scripts/package-update.py <候选应用> <新输出目录> <ZIP所在目录的URL> <Sparkle的bin绝对路径> <钥匙串渠道> --notes <更新简介文件>`。更新简介可省略。验证签名、公钥与版本相符，确认输出的 DMG、ZIP、更新清单及 SHA256。正式发布时先上传 ZIP 和 DMG，验证下载后再替换固定地址的 appcast.xml。首次启用时提示构建 9 用户覆盖安装一次带更新器的 DMG。

发现问题时先从清单撤下问题构建，再使用更大的构建号重新发布修复版。还能启动 Sono 的用户可以在「关于」检查更新。启动即闪退的用户应退出 Sono，再将修复 DMG 中的应用拖入「应用程序」覆盖原应用。保留原用户资料与偏好。应用覆盖安装后应核对版本、资料库和账号读取。

发布前在 `ReleaseHistory.json` 增加该构建的版本和更新项。每条记录含 `version`、整数 `build` 以及可选的「新增」「优化」「修复」文字数组。应用内更新记录和打包生成的更新简介来自这份资料。隔离测试可以通过 `SONO_RELEASE_HISTORY` 指定另一本记录。

上传后运行 `python3 scripts/verify-published-update.py <appcast 地址> <构建号> <sign_update 路径> <钥匙串渠道> <验收临时目录>`。脚本从实际地址下载 ZIP，核对长度、签名和包内版本。

撤下 appcast 中的构建后，Sono 会在下一次检查或开始下载前重新确认。已经校验并准备安装的包仍可离线安装，也可能在选择「稍后」后于退出时安装。发现这类问题时，发布更高构建号的修复包，并保留修复 DMG 的覆盖安装入口。

打包脚本会检查装盘目录及扩展属性，制镜后只读挂载复核签名和构建号。对外发布时，在发行说明中关联与实际出包一致的源码标签或源码归档。应用内更新 ZIP 用于安装。

## 生产渠道

生产公钥使用钥匙串账号 `sono-music-production`。保管私钥的加密备份。生产安装包使用原生应用标识，更新清单固定在 `https://raw.githubusercontent.com/853578158/SONO-MUSIC/main/updates/appcast.xml`。ZIP 存在对应构建的 GitHub Release，保留每版独立附件地址。先公开并验证附件，再更新清单。维护者可提交空频道以撤回当前更新，随后发布更高构建号的修复版。

首次克隆后安装 Gitleaks 8，运行 `scripts/install-hooks.sh`。如果扫描器不在 PATH，将 GITLEAKS_BIN 设为其可执行文件的绝对路径。安装器配置共享工作树使用的 Git 钩子及本地排除规则。扫描器失败时推送中止。

生产打包时在 package-update.py 的原参数后追加 `--draft-tag 'v1.12.8-(20)' --release-notes <已复核的公开发行说明>`（后续版本替换标签）。先安装并登录 GitHub CLI，确保 gh 在 PATH。脚本核对最终 ZIP、DMG、SHA256SUMS.txt 和生产 appcast，要求当前工作树干净且 HEAD 与已推送的发行标签一致。只创建草稿；正式公开由发布者确认。普通验收包沿用原命令。

已生成的同一套附件可运行 `python3 scripts/draft-release.py <附件目录> <标签> <sign_update> <钥匙串渠道> --check-only`。完成隐私复核后，将 --check-only 替换为 --release-notes 和公开发行说明的路径即可创建草稿。若上传中断，先在 GitHub 检查同标签草稿及三个附件的完整性，再决定补传。公开后核对真实下载，再启用固定地址的 appcast。
制作 DMG 的 Python 环境需安装 ds_store 1.3.1，用于保存访达窗口和图标布局。
