# BLEUnlock 1.14.0 · 个人测试版

基于 ts1/BLEUnlock 的 2eeb35d。macOS 12 以上。保留 jp.sone.BLEUnlock 标识以沿用偏好设置。本地临时签名与上游签名不同，系统可能要求重新授权。请先退出旧版，再单独打开测试版。不要同时运行两个版本。返回旧版时先退出测试版。默认关闭上游版本检查。

## 操作

- 左键打开实时面板。铅笔可重命名，清空名称恢复默认。右键或点设置图标打开经典菜单。
- 在 Device 菜单切换监测设备。每台设备可设置独立的靠近和离开阈值，同一时间仅监测一台。
- 暂停 5、15、30 或 60 分钟。暂停期间离开不会自动锁屏。立即锁屏仍可用。退出 App 会结束暂停。
- 建议保留 Wake without Unlocking。该模式不会自动输入密码。新配置默认开启。Wake on Proximity 仅用于在确认设备返回时唤醒屏幕。
- 合盖时不主动唤醒或自动输入密码，包括接着外接屏的情况。手动锁屏时设备仍在旁边，须自行解锁。
- 暂停播放支持 Music 和 Spotify。需要自动化授权，仅在单个受支持播放器正在播放、曲目可识别时暂停。曲目或暂停位置改变后不恢复。
- 诊断默认关闭。在经典菜单开启诊断，用控制台筛选 jp.sone.BLEUnlock 的 Unlock 类别。详情见 [锁屏与权限](macos-unlock.md)。

## 验证

在仓库根目录运行 `zsh tools/test-local.zsh`。测试不发送真实键盘事件，也不连接播放器。构建本地版本可用以下命令。

```sh
xcodebuild -project BLEUnlock.xcodeproj -scheme BLEUnlock -configuration Release -derivedDataPath .build/Local CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual build
```

实机验收建议保持 Gateway 开启，接电合盖五分钟后核查 BLEUnlock 的 UserIsActive 请求，再断电复测。随后检查开盖后离开和返回、手动锁屏、暂停到期、蓝牙重开以及连续七天运行。系统维护唤醒与 BLEUnlock 主动亮屏应分开统计。

## 来源

锁屏目标检查、权限引导和模拟事件测试来自 [finemax 的 #195](https://github.com/ts1/BLEUnlock/pull/195) 与 [sanbu3 的 #198](https://github.com/ts1/BLEUnlock/pull/198)，参考提交 d9389f8、b58dab4、2225a08。信号与界面设计参考 #186、#189、#199。此版本未经上游发布。
