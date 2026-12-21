# 正式签名配置

CI 出包默认用仓库内公开的测试密钥签名（签名固定、可覆盖安装，但不能上架）。
按本文配好四个 Secrets 后，CI 会自动切换成正式发布密钥签名，产物可直接用于上架。

## 一、生成签名密钥库

只需要做一次，之后务必把 `.jks` 文件妥善备份——丢了就无法再发布能覆盖安装的新版本。

需要 JDK 里的 `keytool`（Android Studio 自带的 JDK 里就有）。

```bash
keytool -genkeypair -v \
  -keystore quickwrite-release.jks \
  -storetype JKS \
  -keyalg RSA \
  -keysize 2048 \
  -validity 10000 \
  -alias quickwrite \
  -dname "CN=Yunmeng, O=Yunmeng, C=CN"
```

执行过程中会要求设置两处口令：密钥库口令（store password）和密钥口令（key password），
两者可以直接相同，记到密码管理器里。

## 二、取出密钥库的 base64

GitHub Secrets 只能存文本，因此需要把 `.jks` 转成单行 base64。

macOS / Linux：

```bash
base64 -w 0 quickwrite-release.jks > keystore.b64
```

Windows PowerShell：

```powershell
[Convert]::ToBase64String([IO.File]::ReadAllBytes("quickwrite-release.jks")) | Set-Content keystore.b64
```

## 三、写入仓库 Secrets

打开仓库 `Settings → Secrets and variables → Actions → New repository secret`，依次添加：

| Secret 名称 | 内容 |
| --- | --- |
| `ANDROID_KEYSTORE_BASE64` | 上一步 `keystore.b64` 的全部内容（单行，不要带引号） |
| `ANDROID_KEYSTORE_PASSWORD` | 密钥库口令 |
| `ANDROID_KEY_ALIAS` | 密钥别名，如 `quickwrite` |
| `ANDROID_KEY_PASSWORD` | 密钥口令（与库口令相同就填同一串） |

四个缺任何一个，CI 都会按“未配置正式签名”处理并退回测试密钥，不会构建失败——
因此配完之后请确认构建日志里出现 `签名：正式发布密钥（来自仓库 Secrets）`。

## 四、验证签名

每次构建的 `Prepare signing key` 步骤会打印密钥库格式与证书的 SHA256 指纹。
本地装好的包可以用下面的命令取指纹对照：

```bash
keytool -printcert -jarfile Yunmeng-5.3.9900224-android-arm64.apk
```

指纹一致说明签名没换，新包可以直接覆盖安装；指纹不一致则必须卸载旧包才能装。

## 五、注意事项

- `android/key.properties` 与实际密钥库文件都不进版本库（已在 `.gitignore` 中忽略），
  只在 CI 运行时由 Secrets 现场生成。
- `build.gradle.kts` 的判定条件是“`key.properties` 存在且其中指向的密钥库文件真实存在”，
  本地缺密钥库时自动退回调试签名，不会让本地构建报错。
- 换了签名就等于换了应用身份：已装机用户无法覆盖升级，需要通过更新通道提示卸载重装。
  因此正式签名一旦启用，后续不要再更换密钥库。