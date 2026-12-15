# autopilot-git

[English](README.md) | 繁體中文

給用 Claude Code、但不懂 git 的人:git 自動駕駛。裝好就照常寫程式,它會幫你存進度、在程式進主線之前先檢查、壞掉時帶你回到之前的版本。不需要 GitHub 帳號。

## 它會自動做什麼

- **自動開分支。** 專案已經有紀錄的話,第一次要存檔時,Claude 會先開一條名字看得懂的分支,主線不會被弄亂。
- **白話存檔。** 一個功能做完,Claude 就幫你存檔(commit),訊息用你的語言寫,看得懂。
- **適時提醒。** 還沒存的改動累積到約 50 行,Claude 會被叫去判斷功能完成了沒,完成就存。要再多 50 行才會再提醒,不會一直吵。
- **擋機密。** 每次存檔前都會掃一遍改動,有 API key 或私密檔案(`.env`、`*.pem`、`*.key`、`id_rsa*`)就擋下來。訊息只會說是哪個檔、為什麼,不會把 key 印出來。
- **合併前審查。** 一個唯讀的審查員會檢查分支有沒有 bug、機密外洩、資料遺失。嚴重問題 Claude 自己修(最多 2 輪),然後用白話跟你說結果,只問你**一個**問題:現在要合併嗎?
- **自動處理衝突。** 兩個版本打架時,Claude 會自己解,有測試就跑,再告訴你保留了哪一邊。沒把握就取消合併、說明原因,檔案不會不見。
- **時光機。** 回到之前的版本,什麼都不會被刪掉。還沒存的改動會先收進 stash,Claude 也會告訴你怎麼拿回來。
- **不用 GitHub。** 全部在本機運作。如果有設定遠端,同一個問題會順便問要不要上傳。
- **資料夾還沒用 git?** Claude 會問你一次要不要開始幫你存進度,同意才設定。

## 你可以這樣說

| 想做的事 | 可以說 |
|---|---|
| 收工並合併 | 「好了」、「收工」、「完成了」 |
| 回到之前 | 「回到剛剛」、「上一版比較好」、「復原」 |

Claude 判斷功能做完時,也會自己啟動。

## 安裝

```
/plugin marketplace add <owner>/autopilot-git
/plugin install autopilot-git@autopilot-git
```

TODO:repo 公開後,把 `<owner>` 換成實際帳號。也可以用本機路徑:`/plugin marketplace add /path/to/autopilot-git`。

不想安裝、只想試用:

```
claude --plugin-dir /path/to/autopilot-git
```

## 關閉

在某個 repo 裡關掉:

```
git config autopilot.enabled false
```

這個 repo 的所有 hook 都會安靜。改回 `true`(或移除設定)就會重新啟用。

## 安全保證

- 永遠不 force push(`--force`、`-f`、`--force-with-lease` 都會被擋)。
- 永遠不 `git reset --hard`、`git clean -f`(會被擋,改走時光機)。
- 還原之前,沒存的改動(含新檔案)一律先 stash。
- 被擋下的機密不會印出來。
- 合併後只用 `git branch -d` 刪分支,還沒合併的分支它不會刪。

## 威脅模型

這個安全 hook 防的是 Claude「不小心誤用」,不防惡意 prompt injection,也不防刻意混淆(用變數拼指令名、`eval` 之類)。它用一個小解析器讀 shell 命令:命令提到 `push`、`commit`、`reset`、`clean`,又用了解析器看不懂的寫法,就直接**擋下**(fail-closed),請 Claude 改用簡單寫法。會被擋的寫法:

- ANSI-C 引號 `$'...'`
- 命令同時含 `<<` 時的算術 `((`、`$[`(位移可能被誤認成 heredoc);單純的 `$((2+2))` 不受影響
- 整個命令名就是變數(`$g push`、`${g}t push`);`$HOME/bin/tool`、`"$(...)"/script.sh` 不擋
- `--git-dir`、`--work-tree`、`GIT_DIR=`、`GIT_WORK_TREE=`
- `git -c alias.x=...`
- `git add -e/-p/-i` 和 `git commit` 串在同一條命令

已知限制:

- 這項檢查只在「目前資料夾是啟用中的 repo」,或命令含 `cd`/`pushd` 進某個 repo(或解析不了的路徑)、`-C`、`--git-dir`、`--work-tree`、`GIT_DIR`、`GIT_WORK_TREE` 時才跑。已停用的 repo 或非 repo 資料夾保持安靜。
- 命令裡完全不含上述四個字的動態寫法(例如用片段拼出字串再 `eval`)不會檢查。
- 同一條命令裡,commit 前由其他命令產生的檔不會被掃;只跟蹤 commit 前的 `git add`。
- 每個 git 動作會對目前資料夾檢查;若命令換過目錄(`cd`、`git -C`),也對那個目錄檢查,任一邊不通過就擋。目前的 repo 在預設分支時,`cd ~/other-repo && git commit` 即使另一個 repo 沒問題也會被擋。
- 多行的 `git commit -m "..."`,訊息文字含上述構造字(例如 `((`、`--git-dir`)會被誤擋;訊息請改用 heredoc:`git commit -m "$(cat <<'EOF' ... EOF)"`。
- `git add` 預掃與 `gitleaks` 檢查不處理引號特殊的檔名。
- 事先用 `git config alias.x` 定義的別名不會被追蹤。
- 有裝 `gitleaks` 但執行出錯時,commit 會被擋,直到修好或執行 `git config autopilot.enabled false`。

## 已知限制

- Windows 還沒測過。hook 是 bash 腳本,需要 Git Bash。
- Claude Code 內建的 checkpoint 不包含透過 Bash 指令做的改動。
- skill 不保證會自動觸發。沒反應的話,直接跟 Claude 說(「收工」、「回到剛剛」)就好。
- 機密掃描靠 regex 規則,不保證抓得完;有裝 `gitleaks` 的話會再多掃一層。
- 只測過英文和中文。

## 開發

```
bash tests/run.sh          # hook 測試
claude plugin validate .   # 檢查 plugin 設定檔
```

## 授權

MIT,見 [LICENSE](LICENSE)。
