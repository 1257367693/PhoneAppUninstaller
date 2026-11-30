# 手机应用卸载器（ADB 图形界面）

Windows 上输入包名就能卸载手机应用，系统应用会自动 su 提权。

## 为什么不是 .exe

生成 .exe 需要编译器或打包器，这台机器上 `csc.exe`、`dotnet`、`gcc` 都不可用，
pip 也没有网络装 PyInstaller，所以打包成 exe 这一步做不了。

改成了 **PowerShell + WinForms** 的原生窗口程序，配 `.cmd` 双击启动器，
双击之后和 exe 一样：窗口直接弹出，没有黑色命令行窗口。

想变成真 .exe，联网后在本目录执行一次即可：

```powershell
Install-Module ps2exe -Scope CurrentUser -Force
Invoke-PS2EXE .\PhoneAppUninstaller.ps1 .\手机应用卸载器.exe -noConsole
```

## 用法

1. 双击 `PhoneAppUninstaller.cmd`
2. 手机插好数据线，开启「USB 调试」
3. 点「刷新设备」
4. 左侧列表搜中文名或包名，单击选中（自动填入右侧），或直接在右侧输入框敲包名
5. 点「卸载」，或直接按回车

双击列表项 = 选中并立即卸载（会先弹确认框）。

## 功能

| 功能 | 说明 |
|---|---|
| 应用列表 | 中文名 + 包名 + 系统/用户类型，用户应用标蓝 |
| 中文名 | 来自 `labels.json` 标签库；查不到的按厂商规则归类 |
| 搜索过滤 | 中文名和包名都能搜；「只看用户应用」过滤掉系统应用 |
| 卸载 | 先试普通卸载，被拒绝时自动 `su -c` 提权重试 |
| 彻底卸载 | 勾选后对用户应用走 `pm uninstall`，连数据一起删 |
| 恢复安装 | 对系统应用执行 `cmd package install-existing` |
| 输入法防护 | 包名匹配 inputmethod/ime/keyboard 时额外提醒可能失去键盘 |
| 日志 | 每步操作带时间戳，标注 OK / FAIL |

## 中文名是怎么来的

安卓的 `dumpsys`、`pm` 都不提供应用显示名，设备上也没有 aapt，
所以要拿到「微信」而不是 `com.tencent.mm`，只能靠标签库。

`labels.json` 里是 280 条常见应用和 MIUI 系统应用的中英对照，覆盖这台机器
435 个包中的 279 个。剩下 148 个按包名规则自动归类：

| 规则 | 显示 |
|---|---|
| 含 `overlay` / `.rro` | 资源覆盖层 |
| `com.qualcomm*`、`com.qti*`、`vendor.qti*` | 高通组件 |
| `com.google*` | 谷歌组件 |
| `com.miui.*`、`com.xiaomi.*` | 小米组件 |
| `com.android.*` | 安卓组件 |
| 都不匹配 | 未知应用 |

认错了或者想补充，点界面上的「编辑名称库」直接用记事本改 JSON，
保存后点「刷新设备」生效。格式就是：

```json
{
  "com.example.app": "某个应用"
}
```

## 关于「系统/用户」的判定

按 APK 所在分区判断，不是按 `pm list packages -3`。因为 MIUI 把不少预装
应用放在 `/product/data-app`，`pm` 把它们算作第三方，但实际仍在只读分区，
卸载同样需要 root。「彻底卸载」也会因此自动跳过这些包。

## 原理

全部走 adb，没有额外依赖：

```
普通卸载 : adb -s <序列号> shell "pm uninstall --user 0 <包名>"
提权卸载 : adb -s <序列号> shell "su -c 'pm uninstall --user 0 <包名>'"
恢复安装 : adb -s <序列号> shell "cmd package install-existing --user 0 <包名>"
```

系统分区（`/system`、`/product`、`/system_ext` 等）里的应用，普通身份会被
`only root can delete system app` 拒绝，所以必须有 root。

## 实测记录

在 Redmi 25053RT47C（Android 17，KernelSU）上验证过：

- 识别设备与 435 个应用（系统 342 / 用户 93）
- 恢复 `com.mobiletools.systemhelper` → 成功，正确判定为系统应用
- 再次卸载 → 自动走 su 提权，返回「已卸载（su 提权完成）」
- 卸载后包不可见、进程消失、`-u` 仍可查到（可恢复）

## 注意

- 需要 adb，找不到时会弹窗让你手动指定 `adb.exe`
- 卸载只是对当前用户移除，**恢复出厂设置会全部回来**
- 卸载输入法前先确认还有别的键盘可用
