# Aerial

给 Android TV 装 [Aerial](https://github.com/pengchujin/aerial-tv) 桌面，每次重装或换台电视都要重复折腾一堆事：找最新 APK、连 ADB、小米电视改包名、授一堆系统权限、开默认桌面或无障碍、手机扫码连管理页调布局、一个个改应用名和图标、再慢慢把主屏图标挪顺手。

`aerial.sh` 把整套流程合成了一个交互式脚本：**不想动脑可以直接一路无脑回车**，按默认方案一步到位；**只想用其中某几项也完全可以按需启用**（改包名、清数据会单独询问，6 项配置支持 `Y` 全部执行 / `n` 全部跳过 / `s` 逐项开关）。所有步骤都做了幂等判断，同版本不重复装，已经到位的权限和配置会自动跳过，随时可以重跑。

## 怎么用

克隆仓库运行：

```bash
git clone -b yonsm https://github.com/Yonsm/Aerial.git
cd Aerial
./aerial.sh
```

或者只拉脚本单文件：

```bash
curl -fsSLO https://raw.githubusercontent.com/Yonsm/Aerial/yonsm/aerial.sh
chmod +x aerial.sh
./aerial.sh
```

不传参数默认下载官方最新标准版（下载后会缓存在脚本同目录，下次直接回车复用）；也可以直接传本地 APK 或自定义链接：

```bash
./aerial.sh /path/to/aerial-standard.apk
./aerial.sh https://example.com/aerial-standard.apk
```

## 跑起来是什么样

在小米电视上首次运行的完整过程（大部分提示直接回车用默认值就行）：

```text
$ ./aerial.sh
APK 来源（直接回车下载官方最新标准版，或输入本地路径/URL）: ⏎
==> 下载：https://aerial.qust.me/download/aerial-standard.apk
######################################################################## 100.0%
    已保存到：/Users/you/Aerial/aerial-standard.apk

未检测到 ADB 设备，请输入电视 IP（默认端口 5555）: 192.168.1.88
connected to 192.168.1.88:5555
    已选择设备：192.168.1.88:5555

当前包名：app.orchard.tv（修改包名后将自动禁用应用内更新检查）
检测到小米/红米电视，建议改为 com.ts.launcher 以规避系统限制，是否修改？ [Y/n]: ⏎

==> 解包、改为 com.ts.launcher 并关闭更新检查
==> 重打包并签名
==> 正在安装到 192.168.1.88:5555（包名：com.ts.launcher）...
Performing Streamed Install
Success

是否先执行 pm clear 清空 com.ts.launcher 数据以恢复出厂默认？ [y/N]: ⏎

默认配置包含：
  1. grant_permissions — 授予悬浮窗、无障碍、通知监听等 ADB 权限（接管桌面必需）
  2. setup_home        — 启动 Aerial、AOT 预编译并设为默认桌面或开启 Home Guard
  3. refine_config     — 双排主屏、去玻璃底板、大时钟、全显名称、Lite 动效
  4. remap_name        — 将爱奇艺/优酷/B站/YouTube/SmartTube/蜂蜜/TVBox 等改为简短中文名
  5. remap_icon        — 将 SmartTube/Blbl 图标映射到官方 YouTube/哔哩哔哩图标库
  6. sort_order        — 隐藏无用系统项，按四段式与拼音顺序整理主屏
是否一键应用全部默认配置？[Y(全部) / n(跳过) / s(逐项询问)]: ⏎
    [grant_permissions] 已授予 ADB 系统与通知监听权限
    [setup_home] 已启动并开启 Home Guard 无障碍接管
    [refine_config] 已完成布局与动效设置
    正在通过 ADB 自动打开「个性化」获取连接...
    已自动获取并连接手机管理页（token=a1b2c3d4）
    [remap_name] 已重命名 6 个应用
    [remap_icon] 已映射 2 个应用图标
    [sort_order] 已隐藏 com.android.provision
    [sort_order] 已完成四段式排序（最小移动 9 步）

==> 全部完成
```

如果电视上已经是同一个 `versionCode`，再次运行会自动跳过改包和安装，直接进入配置检查。

## 脚本具体做了什么（以及为什么要这么设）

每一步都有交互确认，想省事就一路回车，有洁癖就按需挑着用，不会强行改你的电视。

### 安装阶段

- **APK 获取与缓存**：默认从官方源下载（主源卡住会自动切备用 GitHub Releases），校验 ZIP 完整性后缓存在本地，后续重跑可直接回车复用，或输入 `r` 重新下载。
- **设备连接**：自动列出已连的 ADB 设备（单台回车确认，多台选编号），没连的话直接输电视 IP 自动 `adb connect`（默认端口 `5555`）。
- **小米改包去更新（可选）**：小米/红米电视系统会拦截第三方桌面包名或限制常驻，检测到这类机型时默认建议改包为 `com.ts.launcher`；改包后签名与官方不同，脚本会顺手关掉应用内更新检查（兼容 R8 混淆版），避免以后弹更新却装不上。非小米电视没有这个限制，默认不改包名，直接保留官方自动更新。
- **版本比对与清数据（可选）**：装之前先比对 `versionCode`，版本相同直接跳过改包和安装，方便以后随时重跑补配；签名冲突时会提示是否卸载旧版再装；装完后也可以按需 `pm clear` 恢复出厂默认。

### 配置阶段（`Y` 无脑全跑 / `n` 跳过 / `s` 逐项按需启用）

1. **`grant_permissions` — 一次性授完系统权限**
   - *为什么*：接管桌面、后台保活和读取系统状态需要悬浮窗、安全设置、通知监听、自启动等权限，拿电视遥控器一层层点进去非常折磨，用 ADB 一次授完最省心。
2. **`setup_home` — 启动、预编译并接管主页键**
   - *为什么*：不设默认桌面或不开 Home Guard 无障碍，按遥控器主页键还是会弹回满屏广告的原厂桌面；顺手跑一次 `speed` AOT 预编译，能让电视端切换和滑动明显更跟手。非小米直接设默认桌面，小米自动开无障碍接管。
3. **`refine_config` — 调整主屏布局与动效**
   - *为什么*：单排和玻璃底板在大屏上展示的应用偏少，低配电视开完整动效也容易掉帧。脚本通过广播改成双排主屏、去玻璃底板、大时钟、显示全部应用名和 Lite 动效，兼顾信息密度和流畅度。
4. **`remap_name` — 统一简短中文名**
   - *为什么*：TV 端不少应用原名又长又杂（比如「银河奇异果」「CIBN酷喵影视」「云视听小电视」），摆在一起容易截断还不好认。统一改成顺眼的四字短名（爱奇艺果、优酷酷喵、哔哩云视、哔哩哔哩、油管视频、智能油管、蜂蜜影视、宝盒影视、索尼精选、小米龙虾），扫一眼就能定位。
5. **`remap_icon` — 替换第三方客户端图标**
   - *为什么*：SmartTube、Blbl 这类开源客户端自带图标放在电视桌面上风格割裂。脚本会把它们映射到 Aerial 内置图标库里的官方 YouTube 和哔哩哔哩图标，整体观感整齐很多。
6. **`sort_order` — 隐藏冗余项并按四段式整理主屏**
   - *为什么*：电视装完几十个应用和一堆自带系统组件后，默认顺序完全是乱的，找常用 App 要翻半天，系统向导这类用不着的图标还占格子。脚本会隐藏无用系统项，再按四个区段排好：
     - **常用影音前置**：Televe、腾讯、爱奇艺、优酷、芒果、B 站、影视/网盘、Netflix、YouTube、SmartTube 等，开机焦点就在最常用的位置；
     - **第三方应用**：按中文拼音排序，找不常用的 App 不用满屏翻；
     - **其余系统应用**：按中文拼音排序，后面紧跟输入源（`input:`）与文件夹（`folder:`）；
     - **尾段系统工具**：按「智能家居/语音 → 电视/播放器/相册 → 投屏/管家/生活 → 应用市场与系统设置」收尾，不占前排位置，要用时直接拉到底就能找到。
   - 排序时用 LIS（最长递增子序列）计算最小移动步数，只动必须挪的图标，不会把电视主屏挪得满屏乱跳。

其中后三步需要连电视的手机管理页：脚本会自动通过 `adb forward` 转发端口，优先尝试本地读取或用 ADB 呼出控制中心 + `uiautomator` XML 解析（macOS 下还能用 Vision 截屏 OCR 兜底）拿到 `token`。万一电视息屏或没识别到，按提示在电视打开「个性化」页面回车重试，或者手动粘贴 URL/token 即可。

## 依赖

- **基础**：`bash`、`adb`、`curl`、`unzip`、`python3`
- **改包名时才需要**：`apktool`、`zipalign`、`apksigner`、`keytool`（会自动找本机 Android SDK 的 `build-tools`，没有本地签名库时自动生成）
- **macOS 可选**：`swift`（用于截屏 OCR/二维码兜底识别，以及中文应用名转拼音排序）

## 仓库分支

- `yonsm`（默认）：`aerial.sh` 脚本独立分支
- `main`：同步上游 [pengchujin/aerial-tv](https://github.com/pengchujin/aerial-tv)
- `power`：基于 `main` 的特性分支（无信号源时在控制中心展示电源按键）

> 运行前记得先在电视上打开 **ADB 调试**，首次连接时在电视屏幕点一下允许授权。


