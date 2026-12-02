# 轻缺口 · BeLight

轻缺口是一款用 Flutter 编写的中文 Android 应用。你可以记录三餐、运动和体重，在首页查看今天的热量收支，再从历史记录回看变化。

**[下载最新版 Android APK](https://github.com/hzz219/BeLight/releases/latest/download/BeLight.apk)** · [查看版本说明和历史版本](https://github.com/hzz219/BeLight/releases)

适用于 Android 6.0 及以上版本。

## 使用方式

- **日常记录**：手动添加饮食和运动，从食物库搜索常吃的食物，或复用已经保存的餐食。基础记账可以离线使用。
- **计划与回顾**：根据个人档案和计划查看每日预算，记录体重，按日期查看饮食和运动明细。
- **可选 AI 估算**：在设置中配置兼容接口、模型和自己的 API 密钥，用文字或照片估算餐食。估算结果可以在入账前修改。

记录保存在设备上的 SQLite 数据库中，API 密钥使用系统安全存储。使用 AI 分析时，应用会将本次描述、所选照片及相关当日状态发送给当前启用的服务商。

## 从源码运行

本项目使用 Flutter 3.32.8、Dart 3.8.1 验证。准备好 Android SDK，连接一台 Android 6.0（API 23）或更高版本的设备，或启动相应的模拟器，然后在仓库根目录运行：

```sh
flutter pub get
flutter run
```

运行静态检查和单元、组件测试：

```sh
flutter analyze
flutter test
```

## 许可证

项目代码采用 [MIT 许可证](LICENSE)。随应用分发的 Barlow Condensed 字体采用 [SIL Open Font License 1.1](assets/fonts/OFL.txt)。
