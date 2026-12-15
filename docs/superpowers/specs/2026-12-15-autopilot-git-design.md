# autopilot-git — 讓 vibe coder 不用懂 git 的 Claude Code plugin(v0.1 計畫)

## Context

**為什麼做**:vibe coder 用 Claude Code 寫程式,常踩三個坑:①忘記 commit / 一個巨大 commit 包全部,壞了回不去;②分支、merge、衝突看不懂,不敢動;③`/ship`、`/code-review` 這些工具存在,但不知道何時該打。目標:**裝了就生效、不用打任何指令**,git 在背後做好,用白話告訴使用者發生什麼;merge 前有審查關卡。老手若裝了 codex/agy,v0.2 起加跨模型審查。

**已存在的東西(誠實面對)**:自動 commit 類已有 branch-lifecycle(每輪 commit+自動 merge,~10★)、shipit、Claude-Code-Guardrails(53★)、多個 savepoint 類存檔工具;跨模型審查有 openai/codex-plugin-cc(官方,只 Codex)、claude-prism、dispatch。內建 `/ship` 只支援 GitHub+`gh`、要手動打、規定不 merge。(以上只看搜尋摘要,沒開 repo 讀程式碼,信心中。)
**還沒人做好的空白 = 這個 plugin 的賣點**:①白話 UX(新手看得懂的 commit、衝突說明、時光機)②merge 前審查關卡(自修→問一次→merge)③不需要 GitHub。

**名字**:`autopilot-git`(白話:git 自動駕駛)。`savepoint` 撞名嚴重(884js 等多個同類工具 + npm 已占);`git-butler` 會跟知名工具 GitButler 混淆。`git-autopilot` 查過撞名嚴重(npm 已占、GitHub 有同功能 repo),改用 autopilot-git(npm 可用;GitHub 只看前幾頁)。

**位置**:`~/IanLin/Projects/autopilot-git`(新 git repo)。上傳公開 GitHub 不在本計畫內,做完另外問。

## 決策表(grill-me 定案)

| # | 決策 | 理由 | 否決的選項 | 影響 |
|---|---|---|---|---|
| 1 | 做法:hooks + skills + 審查 agent | 唯一真正「不用打指令」又不需 GitHub | 只寫 skill(長對話會忘)、串 /ship(強制 GitHub) | 要寫 hook 腳本與測試 |
| 2 | 目標:新手+老手,新手核心優先 | 使用者選的痛點全在新手側 | — | 外部審查延到 v0.2 |
| 3 | 裝了就全部 repo 生效 | 新手不用設定 | 每 repo 問一次、預設關 | 提供 `git config autopilot.enabled false` 關閉 |
| 4 | 非 repo:Claude 問一次後 git init + .gitignore | 新手常見;SessionStart 不能直接問,改注入指示讓 Claude 問 | 自動 init、不處理 | `$HOME`、`/`、已在別的 repo 內 → 不提 init |
| 5 | 功能完成才 commit,白話訊息(使用者的語言) | 歷史乾淨又回得去 | 每輪存、每次問 | 中間靠內建 checkpoint(不含 Bash 改動,已知限制) |
| 6 | 第一次要 commit 時才開分支(有意義的名字) | SessionStart 時不知道要做什麼 | 進 session 就開、不開分支 | 新 repo 無 commit → 第一個 commit 直接落在預設分支 |
| 7 | Stop hook:未存改動 ≥50 行才擋,且比上次提醒時再多 ≥50 行才再擋 | 少吵、少花 token;不加門檻遞增會每輪都擋 | 每次擋、只提醒 | 需在 `.git/autopilot/` 記一個數字;未追蹤檔的行數要算進去 |
| 8 | 每次 commit 前硬性擋機密 | 自動 commit+push = 自動把 key 推上 GitHub | 只靠 .gitignore、只靠審查 | PreToolUse(Bash) 攔 `git commit` |
| 9 | merge 前審查:Claude 審查 agent;嚴重問題自修重審最多 2 輪,還不過才白話說明卡點 | 新手看不懂審查意見 | 列給使用者選、只擋嚴重 | v0.2 加 codex/agy 平行審,Claude 合併去重、逐條查證 |
| 10 | merge 前白話說明 + 問一次(有 remote 時同一問含 push) | 一個確認就好 | 自動 merge、只開 PR、分開問 | 永不 force push;merge 後 `git branch -d` 已合併分支 |
| 11 | 衝突:Claude 解 → 有測試/build 就跑 → 白話說明保留哪邊;沒把握 `git merge --abort` | 不把問題丟回給看不懂的人,也不靜默解錯 | 全讓 Claude 解、每個都問 | — |
| 12 | v0.1 含時光機 skill | 「壞了回不去」是痛點核心;/rewind 不管 git、跨 session 無效 | 靠 /rewind、放 v0.2 | 還原前 `git stash push -u`(含未追蹤檔);不用 `reset --hard` |
| 13 | hook 用 bash;不依賴 jq | git 是必需品,Windows 版 git 附 Git Bash;新手機器不一定有 jq | node、python | 從 stdin 原始字串 grep 需要的欄位(shortcut 註解);Windows 未實測 |
| 14 | 授權 MIT;README 英文 + 中文版 | 開源慣例 | — | — |

## 架構(plugin 檔案)

```
autopilot-git/
  .claude-plugin/plugin.json        # 只需 name/description/version
  .claude-plugin/marketplace.json   # repo 自己就是 marketplace,source "./"
  hooks/hooks.json                  # {"hooks":{SessionStart, Stop, PreToolUse(matcher "Bash")}}
  scripts/lib.sh                    # 共用:enabled?、預設分支偵測、改動行數計算、特殊狀態偵測
  scripts/session-start.sh
  scripts/stop.sh
  scripts/pre-bash.sh
  skills/wrap-up/SKILL.md           # 收工:審查→自修→說明→問→merge/push
  skills/time-machine/SKILL.md      # 回到之前的版本
  agents/reviewer.md                # 唯讀審查 agent(分支 vs 預設分支 diff,依嚴重度排)
  templates/gitignore               # .env*、*.pem、*.key、node_modules、.DS_Store…
  tests/run.sh                      # 純 bash 測試,建暫存 repo、餵 JSON 給腳本
  README.md / README.zh-TW.md / LICENSE
```

### session-start.sh(注入 additionalContext,不擋)
- `git config autopilot.enabled` = false → 什麼都不做。
- 不是 repo:cwd 是 `$HOME`、`/` → 什麼都不說;否則注入「先問使用者一次要不要開始幫他存進度;同意才 `git init` + 複製 templates/gitignore」。
- 是 repo:注入精簡規則(何時 commit、白話訊息、第一次 commit 才開分支、做完觸發 wrap-up、使用者想回去觸發 time-machine),附**偵測到的預設分支名**(不假設 main)。
- 特殊狀態(detached HEAD、merge/rebase 進行中)→ 注入「先別自動做事,用白話說明現在狀態並問使用者」。

### stop.sh
- stdin 含 `"stop_hook_active":true` → exit 0。停用 → exit 0。
- 改動行數 = `git diff HEAD --numstat` 加總 + 未追蹤且未忽略檔案的行數(跳過二進位)。乾淨 → 清掉記錄。
- 行數 ≥50 且 ≥ 上次提醒值+50 → 輸出 `{"decision":"block","reason":"…判斷功能是否完成;完成就白話 commit,沒完成就直接停…"}` 並寫入 `.git/autopilot/last-nudge`。

### pre-bash.sh(PreToolUse, matcher "Bash")
- stdin 原字串含 `git commit`:
  - 在預設分支且 repo 已有 commit → deny:「先 `git switch -c <描述性名字>` 再 commit」。
  - 機密掃描**整個工作區改動**(`git diff HEAD` + 未追蹤未忽略檔),不只 staged——因為 `git add . && git commit` 串在一起時,hook 執行當下還沒 add。檔名:`.env*`(`.env.example` 除外)、`*.pem`、`*.key`、`id_rsa*`;內容 regex:`sk-`、`sk-ant-`、`AKIA`、`ghp_`、`github_pat_`、`xox[bp]-`、`-----BEGIN .*PRIVATE KEY`。有 `gitleaks` 就改用它。命中 → deny,白話說明哪個檔、為什麼(不印出 key 本身)。
- 含 `git push` 且含 `--force`/`-f`/`--force-with-lease` → deny。
- 含 `git reset --hard`、`git clean -f` → deny,提示改用 time-machine。
- deny 格式:`{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"…"}}`。

#### 威脅模型 / 已知限制
- 防的是 agent 「誤用」,不防惡意 prompt injection 或刻意混淆(變數拼字等)。hook 用小型解析器讀 shell 命令;看不懂的寫法一律 fail-closed deny,理由請 agent 改用簡單寫法。
- 原始字串 pre-gate(在 awk 解析前、沒有字面 `git` 也要跑):命令含 `push`/`commit`/`reset`/`clean` 任一字,且含下列任一構造 → deny:`$'`;命令同時含 `<<` 時的 `((`、`$[`(`$((2+2))` 不算);整個命令字就是 `$name`/`${name}`(含引號;後面接 `/` 的如 `$HOME/bin/x`、`"$(...)"/x` 不算)的變數展開;`--git-dir`/`--work-tree`/`GIT_DIR=`/`GIT_WORK_TREE=`;`-c alias.`。比對前先去掉 heredoc 內容與一般 `-m "..."`/`-m '...'`(不含 `$`/反引號)的訊息文字;偵測 heredoc 時忽略引號內與 `((...))`/`$[...]` 內的 `<<`(awk 解析器同樣)。
- gate 只在「目前資料夾是啟用的 repo」或「命令含 `cd`/`pushd` 進 repo(或無法解析的路徑)、`-C`、`--git-dir`、`--work-tree`、`GIT_DIR`、`GIT_WORK_TREE`」時跑;已停用的 repo、非 repo 資料夾不打擾。
- 每個 git 動作對目前資料夾與解析出的 cd/`-C` 目錄各評估,任一邊 deny 即 deny(取捨:目前 repo 在 main 時 `cd 別的 repo && git commit` 會被擋)。各目錄各自判斷 `autopilot.enabled`。
- 機密掃描用 `grep -a`(含 NUL 檔);同一命令內 `git add <args>` 在 commit 前,用 `git add --dry-run <args>` 取得會加入的檔(含 `-f` 的 ignored 檔)一併掃;`git add -e/-p/-i` 與 commit 串接 → 直接 deny(互動式、無法預掃)。gitleaks exit 0 通過、99 視為命中、其他 → deny。
- 不處理:不含上述危險字的動態構造(`eval` 拼字等)、commit 前由其他命令產生含機密的檔、`git config alias.x` 事先定義別名、特殊引號檔名的 add look-ahead、add -f 的 ignored 檔不進 gitleaks。已知誤擋:多行 `-m "..."` 訊息含構造字(改用 heredoc 寫法)。

### skills/wrap-up(觸發:Claude 判斷功能完成,或使用者說「好了/收工/done/ship it」)
1. 確認改動已 commit 在工作分支上。
2. 派 `reviewer` agent 審分支 diff;Claude 逐條查證;嚴重問題自修 → 重審,最多 2 輪;仍不過 → 白話說明卡點、停。
3. 專案有測試/build 指令就跑。
4. 白話摘要(改了什麼、審查結果)→ 問一次「要合進主線(並上傳到 GitHub)嗎?」。
5. 同意:有 remote 先 `git fetch` + 快轉本機預設分支 → merge 工作分支 → 衝突照決策 11 → 有 remote 就 push(被拒就白話解釋,永不 force)→ `git branch -d`。

### skills/time-machine(觸發:「回到剛剛」「上一版比較好」「undo」)
1. 白話列最近 ~10 個存檔點(時間 + 訊息)。
2. 使用者選一個 → 有未存改動先 `git stash push -u -m autopilot-before-restore`。
3. 還原:從該存檔點開新分支(預設),或使用者要「撤銷某次改動」時 `git revert`。告訴使用者原本的東西還在哪、怎麼拿回來。

## 實作步驟

0. 核准後:問使用者要不要把決策表存進 vault(`03-Resources/autopilot-git 決策.md`,照 Templates/Decision.md);建 `~/IanLin/Projects/autopilot-git`、`git init`,設計寫進 `docs/superpowers/specs/2026-12-15-autopilot-git-design.md` 並 commit;再用 superpowers:writing-plans 拆成 TDD 任務。
1. (已完成)撞名查核 → 定名 autopilot-git。
2. **Spike(丟棄式)**:用一個 echo hook 實際看 PreToolUse/Stop/SessionStart 的 stdin 長什麼樣,確認 `tool_input.command` 欄位、串接指令在 stdin 裡的樣子。結果決定 grep 寫法。
3. 先寫 `tests/run.sh` 的案例(會失敗),再寫 `lib.sh` + 三個 hook 腳本直到全過。
4. 寫 `agents/reviewer.md`、兩個 SKILL.md(description 寫好觸發詞,中英都有)。
5. plugin.json、marketplace.json、hooks.json;`claude plugin validate .`。
6. README(英)+ README.zh-TW + LICENSE。
7. 審查:hook 腳本(資料遺失、機密外洩、指令注入)派獨立 reviewer 審 diff。

v0.2(不在本次):偵測 `codex`/`agy` 平行審查(agy headless 是否唯讀、能不能跑還沒實測)、Windows 實測。

## 驗收(AC)

- AC-1:非 repo 資料夾開 session → Claude 問一次要不要存進度;`$HOME` 下不問。
- AC-2:在預設分支上(repo 已有 commit)要 commit → 被擋,Claude 開有意義名字的分支後 commit 成功;新 repo 第一個 commit 直接成功。
- AC-3:改動 <50 行結束一輪 → 不擋;≥50 行 → 擋一次;同樣改動下一輪 → 不再擋;再多 50 行 → 再擋。新增的未追蹤檔行數有算進去。
- AC-4:工作區有 `.env` 或含 `sk-ant-…` 的檔案時 commit → 被擋,訊息不含 key 本身;`git add . && git commit` 串接也擋得到。
- AC-5:`git push --force`、`git reset --hard` → 被擋。
- AC-6:說「好了」→ 審查 → 白話摘要 → 問一次 → merge(有 remote 則 push)→ 已合併分支被刪。
- AC-7:製造衝突 → Claude 解或 abort,兩種情況都不弄丟檔案,並白話說明。
- AC-8:說「回到剛剛那樣」→ 列存檔點 → 還原;未存改動在 stash 裡找得回來(含未追蹤檔)。
- AC-9:`git config autopilot.enabled false` → 三個 hook 全部安靜。

## 驗證方式

- `bash tests/run.sh`:每個案例建暫存 repo、用 fixture JSON 從 stdin 餵 hook 腳本、斷言輸出(AC-1~5、9 的 hook 部分全自動)。
- `claude plugin validate .`
- 端到端:`claude --plugin-dir ~/IanLin/Projects/autopilot-git` 在一個暫存小專案實跑 AC-1~8,記錄每步結果。
- 已知驗不了:Windows(沒機器)、skill 自動觸發的穩定度(只能多跑幾次觀察,靠改 description 調)。
