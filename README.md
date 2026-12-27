# BatteryTime

菜单栏常驻的电池监控小工具（macOS 13+，Apple Silicon）。

菜单栏是一个**电池形状的图标**，里面直接显示剩余时间；点开有电量、功率、温度、循环次数。

## 功能

- 电池轮廓 + 电量填充 + 图标内文字：放电 `8:14`（灰色填充），充电 `0:44`（**绿色填充 + 绿框**，充满还需），估算未出时显示 `93%`
- **插拔电源立即响应**：监听 IOPowerSources 通知，插上电源马上变绿并显示当前百分比，拔掉马上切回剩余时间
- 每 1 秒刷新一次（直接读 IOKit，不 fork 进程）；睡眠唤醒、切换深色模式后立即重绘
- 菜单里显示：
  - 电量 / 充电状态
  - 剩余时间（或充满还需）
  - **实时功率**（充电/放电，W）
  - 电池温度（°C）
  - 循环次数
- 菜单里可开关「低电量模式」（首次需要一次管理员授权，见下）
- 菜单里可开关「开机自启」
- 菜单里「系统电池图标设置…」：macOS 15 及更早可直接隐藏/显示系统电池；macOS 26 起会打开系统设置（原因见下）
- 菜单里「菜单栏位置」：靠右 / 居中 / 靠左，一键挪位（系统不允许普通拖动，见下）
- 无 Dock 图标、不联网

## 菜单栏位置

macOS 只支持 **⌘-拖动** 调整菜单栏图标顺序，普通拖动无效；App 也没有公开 API
能改这个行为或直接设置位置。第三方图标只能在状态区内排序，不能越过控制中心。

本 App 的做法：系统在**创建状态项时**会读取 `com.local.batterytime` 里的
`NSStatusItem Preferred Position BatteryTime`，所以菜单里的「菜单栏位置」
子菜单会写这个值并重建状态项，实现一键挪位：

| 选项 | 值 | 效果 |
|---|---|---|
| 靠右（靠近系统图标） | 150 | 能到的最右位置 |
| 居中 | 350 | 状态区中部 |
| 靠左 | 650 | 状态区左侧 |

⌘-拖动仍然有效，拖完的位置会被记住（存的就是同一个偏好键）。

## 低电量模式

`pmset` 改 lowpowermode 必须 root，所以第一次切换时会弹一次管理员密码，
安装一条范围极窄的规则：

```
/etc/sudoers.d/batterytime
%admin ALL=(root) NOPASSWD: /usr/bin/pmset -a lowpowermode 0, /usr/bin/pmset -a lowpowermode 1
```

之后切换直接生效、不再询问。不想要这条规则时删掉该文件即可：

```bash
sudo rm /etc/sudoers.d/batterytime
```


## 安装

1. 双击 `BatteryTime.dmg`
2. 把 BatteryTime 拖进 Applications
3. 从「应用程序」打开

想让它取代系统电池图标：系统设置 → 控制中心 → 电池 → 关闭「在菜单栏显示」。

因为只在本机使用，App 是 ad-hoc 签名，没有做 Apple 公证。

## 卸载

菜单里「退出 BatteryTime」，再把 App 拖进废纸篓；开过「开机自启」的话先在菜单里关掉。

## 自己构建

```bash
./build.sh
# 产物：build/BatteryTime.app、build/BatteryTime.dmg
```

注意：这台机器直接调 `swiftc` 会报 Xcode 许可未同意，所以脚本用的是
`/Applications/Xcode.app/.../XcodeDefault.xctoolchain/usr/bin/swiftc` 绝对路径。

预览图标：`./build/BatteryTime.app/Contents/MacOS/BatteryTime --icon preview.png`

## 关于「隐藏系统电池图标」

- **macOS 15 及更早**：菜单项直接改 `com.apple.controlcenter` 的
  `NSStatusItem VisibleCC Battery`，再重启 ControlCenter，一键生效。
- **macOS 26 起**：Apple 把这个开关收进了 ControlCenter 的私有 XPC 接口，
  受 SIP 保护。实测写 defaults 后 ControlCenter 启动时会覆盖，
  `launchctl bootout` 也被 SIP 拒绝（Operation not permitted），
  第三方 App 无法直接改。所以菜单项会跳转到 系统设置 → 控制中心，
  由你在「电池」一栏切换「在菜单栏中显示 / 不显示」。

（验证方式：`layer 25` 的菜单栏窗口数量，隐藏前后会差一个。这是判断
系统电池图标是否真的被隐藏的可靠办法，因为截图需要屏幕录制权限。）

## 对外分发（可选）

自己用不需要开发者账号。发给别人要避免 Gatekeeper 拦截，需要：

1. Apple Developer Program（$99/年）→ Developer ID Application 证书
2. 签名：
   ```bash
   codesign --deep --force --options runtime --timestamp \
     --sign "Developer ID Application: Your Name (TEAMID)" build/BatteryTime.app
   codesign --force --sign "Developer ID Application: Your Name (TEAMID)" build/BatteryTime.dmg
   ```
3. 公证并装订：
   ```bash
   xcrun notarytool submit build/BatteryTime.dmg --keychain-profile notary --wait
   xcrun stapler staple build/BatteryTime.dmg
   ```

## 原理

- 电池数据：`ioreg -rn AppleSmartBattery`（Voltage / Amperage / CurrentCapacity / CycleCount / Temperature）
- 剩余时间：`pmset -g batt`（系统估算）
- 功率：`|Amperage| × Voltage`，单位 W
- 图标：`NSImage` + `NSBezierPath` 手绘电池轮廓、填充和文字，非 template 图片；颜色取自**菜单栏按钮真实的 `effectiveAppearance`**（跟随壁纸明暗，而不是 App 自身外观），每次刷新重绘

## 后续可以加

- 自算估计（最近 10 分钟功率 EWMA）与系统估算并排
- 历史曲线（读 `/var/db/powerlog` 的 `PLBatteryAgent_EventBackward_Battery`）
- 低电量通知
- 功率曲线小窗
