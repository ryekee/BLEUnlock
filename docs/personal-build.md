# BLEUnlock 1.14.0 · 个人测试版

基于 ts1/BLEUnlock 的 2eeb35d。macOS 12 以上。保留 jp.sone.BLEUnlock 标识以沿用偏好设置。签名团队变更时，系统可能要求重新授权。请先退出旧版，将 Hiko 签名公证版装入「应用程序」后再打开。不要同时运行两个版本。默认关闭上游版本检查。

## 操作

- 左键点菜单栏图标打开面板。右键或按住 Control 点按可打开经典菜单。
- 在「状态」页点设备行切换监测设备。点铅笔重命名，清空名称可恢复默认名称。
- 在「状态」页调整自动锁定和唤醒或解锁的信号阈值。每台设备独立保存，同一时间仅监测一台。
- 在「行为」页调整延迟锁定、无信号超时、靠近唤醒、媒体播放和屏幕选项。
- 在「设置」页管理扫描、登录时启动、密码、解锁权限、Platform SSO 和诊断。
- 点底部暂停按钮，选择 5、15、30 或 60 分钟。暂停期间离开不会自动锁屏。可随时点恢复按钮或立即锁定屏幕。退出 App 会结束暂停。
- 建议保留 Wake without Unlocking。该模式不会自动输入密码。新配置默认开启。Wake on Proximity 仅用于在确认设备返回时唤醒屏幕。
- 合盖时不主动唤醒或自动输入密码，包括接着外接屏的情况。手动锁屏时设备仍在旁边，须自行解锁。
- 暂停播放支持 Music 和 Spotify。需要自动化授权，仅在单个受支持播放器正在播放、曲目可识别时暂停。曲目或暂停位置改变后不恢复。
- 诊断默认关闭。在「设置」页开启「记录诊断事件」，用控制台筛选 jp.sone.BLEUnlock 的 Unlock 类别。详情见 [锁屏与权限](macos-unlock.md)。

## 登录时启动

从构建 799 起，macOS 13 及以上使用系统登录项直接打开 BLEUnlock。首次从「应用程序」运行时，若原偏好和旧启动助手均已开启，BLEUnlock 会先确认主程序已获准登录启动，再注销旧助手。macOS 12 继续使用助手。

- 在「设置」页开启「登录时启动」。若系统要求批准，在系统设置的「登录项与扩展」中允许 BLEUnlock。
- 验收时，先退出 BLEUnlock，再注销并重新登录 Mac。确认菜单栏出现一个 BLEUnlock 图标。这样可以排除系统恢复上次窗口的影响。
- 如要回退至构建 798 或原版，先在新版关闭「登录时启动」，安装旧版后再按需开启。

## 验证

在仓库根目录运行 `zsh tools/test-local.zsh`。测试不发送真实键盘事件，也不连接播放器。构建本地版本可用以下命令。

```sh
xcodebuild -project BLEUnlock.xcodeproj -scheme BLEUnlock -configuration Release -derivedDataPath .build/Local CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_STYLE=Manual build
```

实机验收建议保持 Gateway 开启，接电合盖五分钟后核查 BLEUnlock 的 UserIsActive 请求，再断电复测。随后检查开盖后离开和返回、手动锁屏、暂停到期、蓝牙重开以及连续七天运行。系统维护唤醒与 BLEUnlock 主动亮屏应分开统计。

## 来源

菜单栏面板、信号显示逻辑、相关测试及本地化改编自 [KaanErgun 的 #199](https://github.com/ts1/BLEUnlock/pull/199)（`8d551bf`）。个人版保留定时暂停、设备别名、独立阈值和解锁权限管理。

锁屏目标检查、权限引导和模拟事件测试来自 [finemax 的 #195](https://github.com/ts1/BLEUnlock/pull/195) 与 [sanbu3 的 #198](https://github.com/ts1/BLEUnlock/pull/198)，参考提交 d9389f8、b58dab4、2225a08。信号算法参考 #186、#189。此版本未经上游发布。
