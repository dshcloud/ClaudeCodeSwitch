# ClaudeCodeSwitch

Windows 上给 **Claude Code** 做多账号一键切换：双击一个 bat 就换号，**不用走 `/login`**，
而且 memory、会话历史、skills、settings 全都照旧共享。

有多个订阅（额度轮换、个人号 + 团队号）时用得上：一个号撞到 session limit，双击另一个号的 bat，
新开的 Claude Code 立刻用新号继续干活。

## 怎么用

文件名本身就是说明书，按编号点就行：

```
1、新账号登录后-点我保存.bat      ← 刚 /login 了一个号, 点这个把它存下来
3、查看已保存的账号.bat            ← 看存了哪些号 / 现在在用哪个 / 什么时候过期
4、删除不要的账号.bat              ← 删存档 (单个或全部, 连同它的切换文件一起删)
```

点过一次第 1 步之后, 目录里才会出现按**你自己**的账号名生成的切换文件:

```
2、点我切换到-work.bat            ← 名字是你起的, 双击就切到那个号
2、点我切换到-home.bat
```

> 刚下载下来看不到 `2、…` 开头的文件是**正常的** —— 它按你保存的账号名生成,
> 所以仓库里不可能有(也不该有)别人的账号文件。

1. 把这个目录放到本地任意位置（例：`F:\ClaudeCodeSwitch`）。
2. 在 Claude Code 里 `/login` 到 **账号 A** → 双击 **`1、新账号登录后-点我保存.bat`** →
   起个短名字（比如 `work`，回车则用邮箱前缀）→ 自动生成 **`2、点我切换到-work.bat`**。
3. `/login` 到 **账号 B** → 再双击一次 `1、…保存.bat`（比如起名 `home`）→ 生成 B 的切换文件。
4. 从此换号只需双击对应的 `2、点我切换到-xxx.bat`。

每个账号只在**第一次**保存时需要 login 一次，之后永远是双击切换。

## 原理

Claude Code 的登录身份，唯一载体就是这一个文件：

```
%USERPROFILE%\.claude\.credentials.json
```

所以本工具做的事非常简单：**把这个文件换掉**。配置目录（`%USERPROFILE%\.claude\`）完全不动，
因此 memory、`projects\` 下的会话历史、skills、settings 一样都不会变 —— 共享面跟你手动 `/login` 完全一致。

凭据存档放在 **`%USERPROFILE%\.claude\accounts\`**（**不在本仓库里**，绝不会被 git 提交）。

顺带做的一件事：`.claude.json` 里缓存着 `oauthAccount`（账号名、席位类型）。
实测它**不会**因为换了 token 而自动纠正，界面会一直显示切换前那个账号名，
所以切换时会把这两个缓存键清掉（**写盘前先校验 JSON 合法、并留 `.claude.json.bak` 备份**），让 Claude Code 下次启动重新拉取。

## 已知行为（都是实测出来的，别当 bug）

- **正在跑的会话不会被打断。** 它们用的是内存里已有的 token，换文件不影响它们，也不需要关掉。
- **但旧会话可能把切换顶回去。** 一个仍在运行的旧账号会话，在自己刷新 token 时会把
  `.credentials.json` 写回它那个账号。发现"怎么又变回去了"就是这个原因 —— 再双击一次即可；
  想彻底稳定，先关掉旧账号那边的会话。会话越多越容易撞上。
- **切换只对"之后新开的" Claude Code 生效。** 已经开着的窗口不会中途换号。
- **凭据是明文的。** 这不是本工具引入的 —— Claude Code 在 Windows 上本来就把 token 明文存在
  `.credentials.json`。因此：`accounts\` 目录别放共享盘/同步盘，也别提交进任何仓库。
- **账号名只支持字母数字**（`- _` 也行）。它要进 bat 文件名和命令行参数，中文在 cmd 的 GBK 管道里会坏。
- 凭据里的 refresh token 有有效期（约一个月）。过期的号在列表里会标 `[已过期]`，
  切过去仍要 login 一次，重新点一次保存即可刷新。

## 环境

- Windows + Windows PowerShell 5.1（系统自带，不需要装 PowerShell 7）
- 无任何外部依赖（不需要 python、不需要 gh）
- 实测于 Claude Code 2.1.x

## 文件说明

| 文件 | 作用 |
|---|---|
| `1、新账号登录后-点我保存.bat` | 把当前登录的账号存档，并生成它专属的切换文件 |
| `2、点我切换到-xxx.bat` | 自动生成的一键切换文件；**含账号名，故已在 `.gitignore` 里排除** |
| `3、查看已保存的账号.bat` | 列出已保存的号、当前在用哪个、凭据有效期 |
| `4、删除不要的账号.bat` | 删掉不要的存档（输名字删单个、输 `all` 全删；切换文件一起删） |
| `_cc_account.ps1` | 核心逻辑（四个动作：`register` / `use` / `list` / `remove`） |

想改文件名的话，改 `_cc_account.ps1` 顶部那四行变量即可，生成的文件会跟着变。

删掉的切换 bat **绝不会被自动补回**——删除就是删除；只有重新保存（第 1 步）或删掉的存档重新建档时才会再生成。

命令行也能用（不双击的话）：

```powershell
powershell -ExecutionPolicy Bypass -File _cc_account.ps1 -Action list
powershell -ExecutionPolicy Bypass -File _cc_account.ps1 -Action register -Name alice
powershell -ExecutionPolicy Bypass -File _cc_account.ps1 -Action use -Name alice
powershell -ExecutionPolicy Bypass -File _cc_account.ps1 -Action remove -Name alice
```

## 安全说明

- 本工具**只在本机复制文件**，不联网、不上传、不读取对话内容。
- 完整 token 从不打印；列表里做身份比对用的是 refresh token 尾 8 位。
- 仓库里**不包含任何凭据**：`accounts\`、生成的切换 bat、`.claude.json.bak` 全部被 `.gitignore` 排除。

## License

MIT
