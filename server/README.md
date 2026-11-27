# Meterly 同步服务

取代原来的 GitHub 仓库同步。服务器上每台设备只保存一份最新快照，不留历史，也没有提交记录。接口说明见 `sync_server.py` 开头的注释。

当前部署（东京 Oracle）：

| 项目 | 位置 |
|---|---|
| 公网地址 | `https://sync.tinydocklab.top`（Nginx 负责 TLS） |
| 服务 | systemd `meterly-sync`，只监听 `127.0.0.1:8795` |
| 程序 | `/opt/meterly-sync/sync_server.py`（只依赖 Python 标准库） |
| 数据 | `/var/lib/meterly-sync`（DynamicUser，目录权限 0700） |
| 密钥 | 服务器 `/etc/meterly-sync/env`（root 0600）；本机 Keychain：服务名 `sync.tinydocklab.top`，账户 `meterly-sync` |
| Nginx | `/etc/nginx/sites-available/meterly-sync`，模板见 `deploy/nginx-sync.conf` |

更新程序：

```sh
ssh <server> 'sudo tee /opt/meterly-sync/sync_server.py >/dev/null && sudo systemctl restart meterly-sync' < server/sync_server.py
```

测试：`python3 -m unittest tests/test_sync_server.py`
