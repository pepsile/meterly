# 独立采集器自动更新

适用于不运行 Meterly App 的 macOS 和 Windows 设备。已有设备需要先手动安装一次支持更新的版本。请从 [Meterly 正式发布页](https://github.com/pepsile/meterly/releases/latest) 下载并完整解压 `Meterly-Collector.zip`，在解压目录中运行下列命令。首次安装包及其中的启动器需要用户信任，自动更新默认关闭。

## Windows

使用自带 pythonw.exe 的 Python 3.10 或更高版本。在 PowerShell 中运行以下命令。首次安装会提示输入同步密钥，可用 `-DeviceId` 和 `-SyncUrl` 设置设备和服务地址。

```powershell
py -3 -m pip install cryptography
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\install-collector.ps1 -AutoUpdate
```

已有配置时，给安装命令加上 `-KeepConfig` 可原样保留配置和密钥，跳过输入。关闭更新时，使用当前版本安装包运行 `install-collector.ps1 -KeepConfig`，省略 `-AutoUpdate`。重新安装会使用该包中的采集脚本。任务名为 `Meterly Collector`，安装目录为 `%LOCALAPPDATA%\Meterly`。

## macOS

先在 `~/.tokei/config.json` 中配置 `sync_url` 和 `device_id`，通过仅当前用户可读的 `~/.tokei/sync-token` 提供密钥。已有独立同步任务时，先停用原任务，避免重复采集。使用当前登录用户和 Python 3.10 以上版本执行，保留虚拟环境供后续任务使用。

```bash
python3 -m venv "$HOME/.meterly-venv"
"$HOME/.meterly-venv/bin/python" -m pip install cryptography
"$HOME/.meterly-venv/bin/python" install-collector.py --auto-update
```

关闭更新时，用当前版本安装包重新执行最后一行并省略 `--auto-update`。安装目录为 `~/Library/Application Support/Meterly-Collector`，登录任务为 `~/Library/LaunchAgents/com.meterly.standalone-collector.plist`。若保留自己的调度器，可直接把原命令中的 `usage.30s.py` 换成同目录的 `collector_update.py`，保留 `--sync`，无需再安装登录任务。

## 验证与恢复

登录期间每 5 分钟同步一次。启用后，启动器每 24 小时最多自动检查一次正式版。它从固定仓库获取 `collector.json`，核对与 App 相同的发布证书指纹，验证版本和 SHA-256 摘要的签名。仅下载更高版本的 `usage.30s.py`，核对摘要和脚本版本，在临时用户目录加载脚本并检查同步入口。自检不会发起同步。

通过检查后，启动器先保存 `usage.30s.previous`，再原子替换脚本。价格文件、同步配置、密钥、历史和启动器均不随自动更新改写。更换签名证书或更新启动器需要重新安装可信安装包。

检查失败或超时时当次继续使用原脚本。查看安装目录的 `update-error.txt`，或在该目录用任务所用的 Python 执行 `python collector_update.py --check` 获取详细错误。此命令会立即检查并安装可用更新，不执行同步。自检不覆盖真实服务交互。若新版本运行后发现问题，先暂停任务，将 `usage.30s.previous` 复制回 `usage.30s.py`，改为直接运行 `usage.30s.py --sync` 后恢复任务，避免再次自动升级。
