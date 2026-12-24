# LAN Nudge 的 Cubi 套件

給有裝 [Cubi](https://github.com/jc33654/cubi) 的人用的 [LAN Nudge](https://github.com/charliemail/lan-nudge)：互戳、浮層與音效改由 Cubi 呈現，區網收送沿用 LAN Nudge 原版的程式。沒有 Cubi 的人繼續用 LAN Nudge App，兩者用同一個協定（`_lannudge._tcp`，`Wire.version` 1）互通。這個套件不是 LAN Nudge 作者發佈的。

**狀態：實驗中。** 需要 Cubi 0.3.0 以上（桌寵另外要 Cubi 0.4.0 以上，見「桌寵」），用的是 Cubi 的背景服務（預設關；Cubi 0.3 標為實驗中，0.4.0 起是正式功能）。收得到別人戳你（Cubi 畫浮層），也能從套件面板設定名稱與接收設定（暫停接收、超～醒目、點確認才消失、點確認時通知對方已讀）、戳附近的人（可附一句話）；不同 Wi-Fi、同一個 VPN 的人也找得到（見「不同 Wi-Fi、同一個 VPN」）。跟 LAN Nudge v0.6.0 互通：做鬼臉收得到也送得出；開了「點確認才消失」，附訊息的提醒要按「確認」才收起來，按了就回已讀給對方（「點確認時通知對方已讀」預設開，可以關）；對方回的已讀也會顯示出來。

## 安裝

```bash
curl -fsSL https://raw.githubusercontent.com/jc33654/cubi-lan-nudge/main/scripts/install.sh | bash
```

它下載最新 Release 的 `lan-nudge.zip`，檢查完才放進 `~/Library/Application Support/cubi/plugins/lan-nudge`，最後印出接下來的步驟（重開 Cubi、打開背景服務、取名、權限）。各版的變化見 [CHANGELOG.md](CHANGELOG.md)。指定版本：`LAN_NUDGE_VERSION=v0.1.0`；裝自己用 `scripts/build.sh` 打包的 zip：`LAN_NUDGE_LOCAL_ZIP=dist/lan-nudge.zip`（一樣要通過簽章檢查）。

也可以從 Cubi 安裝（需 Cubi 0.4.0 以上，套件 v0.1.2 起）：Cubi 的設定 › 插件 ›「從 Cubi 安裝」，按「檢查更新」，再按 LAN Nudge 那一列的安裝。Cubi 下載的是同一個 Release 的 `lan-nudge.zip`，驗過套件作者的簽章檔（`lan-nudge.zip.sig`）才裝；第一次裝的話，裝好之後套件與背景服務都是關的，要用時到設定頁打開；原本就裝著的，換好後照原本的開關。新的 Release 剛發、簽章檔還沒加上去的那段時間，Cubi 會顯示「下載失敗：GitHub 回應 404…」，這時用上面的指令裝。細節見 Cubi 的 [docs/plugins/install.md](https://github.com/jc33654/cubi/blob/main/docs/plugins/install.md)。

區域網路權限在「系統設定 → 隱私權與安全性 → 區域網路」，這個套件的項目叫 `lan-nudge-helper`（不是 Cubi，也不是原版的「LAN Nudge」）。可能有兩筆同名的，兩筆都要打開。

**它檢查什麼、檢查不到什麼。**

- `lan-nudge.zip.sha256` 跟 zip 放在同一個 Release，只能發現下載壞掉，發現不了 Release 被換掉。
- 真正把關的是輔助程式的簽章：`install.sh` 裡的 `REQUIREMENT` 要求 bundle identifier 與這個套件的自簽憑證（`codesign -R`），不符就不安裝。
- zip 也必須剛好是那四個檔、沒有指向外面的路徑。
- 面板 `index.html` 與 `manifest.json` 沒有簽章：有人換掉 Release 的 zip，可以改面板，但改不了輔助程式（簽章不符就整包不裝）。這個限制是接受的。
- 沒有經過 Apple 公證，所以 `install.sh` 拿掉隔離標記；信任來自上面的簽章檢查，不是 Gatekeeper。
- 檢查完才換上：新的一份在暫存資料夾解開、檢查，再整個換掉 plugins 裡的舊資料夾；中途失敗時舊的不動。換下來的舊資料夾（連同你自己放進 `plugins/lan-nudge` 的檔案）移到系統暫存資料夾（`getconf DARWIN_USER_TEMP_DIR`）的 `lan-nudge-install.*/previous`，不要當成備份。

## 不同 Wi-Fi、同一個 VPN

Bonjour 的廣播不會穿過 VPN，所以不在同一個 Wi-Fi 的人原本互相看不到。套件照 LAN Nudge 0.6.0 的做法補上兩種方式，程式是原版的（`PeerNetwork` 的 `hello`、`scanVPN`、`KnownPeers`）：

1. **記住見過的人（自動）**：在 Wi-Fi 上看到對方時，記下他的憑證指紋前 16 碼、名字和位址。之後 Bonjour 看不到他，就連記下的位址打招呼（`hello`）。時機：對方從 Wi-Fi 消失、網路有變化（開關 VPN、換 Wi-Fi、睡眠喚醒）後 3 秒，以及每 5 分鐘。有回應就在清單顯示「名字（VPN）」，照常可以戳、可以回已讀；沒回應就先從清單拿掉，下一輪再試。收到招呼的一方也會用這條連線的來源位址記下對方。
2. **掃描 VPN（手動）**：面板「附近的人」右邊的按鈕。對這台 Mac 每個 VPN 介面（`utun`、`ppp`、`ipsec`）所在網段的其他位址，在 47123 連接埠各打一次招呼：每次同時 32 個、每個最多等 2 秒；網段比 /24 大時只掃自己所在的 /24，/31、/32 的點對點連線（例如 Tailscale）不掃。/24 最多約 16 秒，結果寫在面板（「上次掃描：…」）。只找得到 LAN Nudge 0.6.0 以上、而且拿到 47123 的裝置。**掃描會在短時間內連線整個網段，公司的資安監控可能視為掃描；在公司 VPN 使用前，請先徵得網管同意。**

**驗證範圍：兩人不在同一個 Wi-Fi、只靠 VPN 的情況還沒在真機上驗過。** 驗過的是：

- 真機兩台：套件版和原版 LAN Nudge，兩台在同一個 Wi-Fi、也都連著同一個 VPN。按「掃描 VPN」有找到對方，互相通知成功。在同一個 Wi-Fi 上 Bonjour 本來就看得到對方，所以分不出通知實際走的是 Wi-Fi 還是 VPN 的位址。
- 自動測試在本機回送介面上走真的雙向 TLS，跑完「記住 → 對方離開 Wi-Fi → 打招呼 → 列成（VPN）→ 戳得到」。
- 這台 Mac 公告的位址裡有 VPN 介面的位址（唯讀查看，沒有連線）。
- 協定與連線程式（`Protocol.swift`、`PeerNetwork.swift`，雙向 TLS 在 `Identity.swift`）是原版 v0.6.0 的同一份原始碼。

沒驗過的是：兩人不在同一個 Wi-Fi 時，隔著 VPN 能不能互連（要看 VPN 允不允許使用者之間直連）、只走 VPN 位址時系統的區域網路權限與防火牆，以及跟原版 App 之間走「記住的人」這條路的實際互通（打招呼、名字後面出現「（VPN）」、只走 VPN 位址的通知）。回應招呼、記下對方的那段是套件自己寫的（照原版 `AppModel` 移植），不是原版的程式碼。

**原版 LAN Nudge 與套件版擇一使用。** 接收改用固定的 47123 連接埠，重開後記下的位址仍然有效。同一台 Mac 上兩個都開時，先開的拿到 47123，另一個改用隨機連接埠：別人掃不到它，記下的位址重開後也會失效。

**安全（照原版的設計，沒有另外改）：**

- 沒有配對、接受任何憑證：在同一個 VPN 網段裡，任何裝了 LAN Nudge 0.6.0 以上或這個套件的人，都掃得到你、戳得到你。不想被戳時用「暫停接收」。
- 任何人附上名字打一次招呼，就會被記下，並以「名字（VPN）」出現在你的清單上；名字是對方自己說的，可以冒用。
- 記住的人最多 50 筆，滿了淘汰最久沒見到的。有人大量偽造憑證打招呼，可以把真正的同事擠出名單（原版在 `PeerNetwork.swift` 的註解裡也寫了）。

**記住的人存在哪裡、怎麼清掉。** 存在輔助程式自己的偏好設定（`cc.dotdot.cubi-lan-nudge` 的 `knownPeers`，格式跟原版相同，但跟原版 App 的設定分開、不互讀）：每人一筆指紋前 16 碼、名字、最多 4 個 IPv4 位址、連接埠與最後見到的時間。只留在這台 Mac：送給 Cubi 的 `state` 只有清單的 id 和名字，log 只寫台數。30 天沒見到自動刪除。要馬上清掉：先在 Cubi 設定的 LAN Nudge 卡片關掉背景服務（不然輔助程式會把記憶體裡的清單寫回去），再執行

```bash
defaults delete cc.dotdot.cubi-lan-nudge knownPeers
```

然後打開背景服務。

## 桌寵（要 Cubi 0.4.0 以上）

在桌面上放一隻 Cubi Cat。預設是關的。

- **打開**：打開 LAN Nudge 的面板，點齒輪展開「接收設定」，最後一行「桌寵」打開，貓就出現在桌面上。
- **選顏色**：開關底下一排是 Cubi 的 10 個顏色，滑鼠停在色塊上會顯示色名。點一個就存起來，開著時桌上的貓立刻換色；沒選過是黃色。
- **關掉**：把同一個開關關掉，貓就收起，選的顏色保留。在 Cubi 的設定 › 插件關掉這個套件的「背景服務」、或移除套件時，貓也會收起。
- 貓在畫面上時，收到的提醒由牠來演。
- **Cubi 是 0.3 的話**：開關與色塊是灰的，旁邊寫「桌寵要 Cubi 0.4 以上」；原本的選擇保留，Cubi 升級之後就生效。套件其他功能在 Cubi 0.3.0 照常可用。

貓平常會做什麼、你打字時牠讀什麼不讀什麼（只有「離上次按鍵過了幾秒」）、開了減少動態效果會怎樣，寫在 [Cubi 的 README](https://github.com/jc33654/cubi)「桌面的貓」一節：那些是 Cubi 做的，不是這個套件。

## 結構

| 路徑 | 內容 |
|---|---|
| `lan-nudge/` | 套件本身（`manifest.json`、面板 `index.html`），安裝時整個資料夾放進 Cubi 的 plugins 資料夾；`bin/` 由 `scripts/build.sh` 放進打包的版本，不進 git |
| `helper/` | 輔助程式（SwiftPM）。Cubi 啟動它、從 stdin 送 `hello`，它從 stdout 回報事件 |
| `helper/Sources/LanNudgeHelper/{Protocol,Identity,PeerNetwork,ReceiveGate,WindowShaker}.swift` | 指向 `upstream/LANNudge/` 原版檔的符號連結，不是複本 |
| `upstream/` | LAN Nudge 的 git submodule，固定在 `scripts/check.sh` 寫的 tag（目前 v0.6.0） |
| `scripts/check.sh` | 確認 `upstream/` 在固定的 tag，建置並測試輔助程式 |
| `scripts/build.sh` | 建 release 版輔助程式、簽章、打包成 `dist/lan-nudge.zip` 與 `.sha256` |
| `scripts/licenses.sh` | 產生跟著輔助程式發佈的 `Licenses.txt` |

## 開發

```bash
git clone --recurse-submodules <這個 repo>
zsh scripts/check.sh
```

已經 clone 但 `upstream/` 是空的：`git submodule update --init`。

跟上 LAN Nudge 的新版本：

1. `git -C upstream fetch --tags && git -C upstream checkout <新 tag>`
2. 改 `scripts/check.sh` 的 `upstream_tag` 與 `upstream_commit`，`git add upstream scripts/check.sh`（`check.sh` 比對的是已經 stage 的 submodule commit，沒 add 前會說還記著舊的）
3. `zsh scripts/check.sh`：連結的 5 個檔有改就重新建置測試；`NudgeViewShim.swift` 抄的 `NudgeView.shakeOffset` 跟原版不一樣時，測試 `theShimShakesAsTheAppDoes` 會失敗，照原版改 shim
4. 看 LAN Nudge 的 Release notes 有沒有協定變動

打包（簽章身分是 `security find-identity -p codesigning` 列出的名稱或 SHA-1；`-` 是 ad-hoc，只能本機試）。會先跑 `scripts/check.sh`；用正式簽章身分時，repo 必須沒有未 commit 的改動：

```bash
zsh scripts/build.sh <簽章身分>
```

## 發佈

一次性準備：

1. 鑰匙圈存取 → 憑證輔助程式 → 製作憑證：名稱 `cubi-lan-nudge`、自簽根憑證、程式碼簽署。只給這個 repo 用，不跟 Cubi 的 `cubi-dev` 共用。
2. 把 `security find-identity -p codesigning` 列出的這張憑證的 SHA-1 填進 `scripts/install.sh` 的 `REQUIREMENT`（格式寫在它旁邊），commit。用它跑一次 `scripts/build.sh cubi-lan-nudge`，解開 `dist/lan-nudge.zip`，`codesign -d -r- lan-nudge/bin/lan-nudge-helper` 印出的 designated requirement 要含同一個 `H"…"`。
3. 匯出 `.p12`，`base64 -i cubi-lan-nudge.p12 | pbcopy`。GitHub repo → Settings → Environments 建 `release`：Required reviewers 勾自己；Deployment branches and tags 只允許 tag `v*`；Environment secrets 加 `LAN_NUDGE_CERT_P12`（貼上）與 `LAN_NUDGE_CERT_PASSWORD`。之後刪掉 `.p12`。
   - **私人 repo 沒有 Required reviewers**：GitHub 的 Free、Pro、Team 方案只有公開 repo 能設這一項。repo 還是私人時，`release` 環境少了「核准」這一道，只剩「只允許 tag `v*`」，所以能 push tag 的人就能讓 job 拿到憑證。公開之後再回來勾 Required reviewers。這個 repo 公開後已經設好。

每次：在 main 上 `git tag vX.Y.Z && git push origin vX.Y.Z`，到 Actions 核准 `release` 環境。`.github/workflows/release.yml` 確認 tag 在 main 上、`install.sh` 有 `REQUIREMENT`，匯入憑證到用完即刪的鑰匙圈，跑 `scripts/build.sh cubi-lan-nudge`（含 `check.sh`），照 `install.sh` 的方式驗簽章，把 `lan-nudge.zip` 與 `.sha256` 掛到 Release。

發版前確認面板的桌寵顏色跟 Cubi 一致：`lan-nudge/index.html` 裡 `cubi-colors` 標記之間的色名與色碼，是從 Cubi 的 `Sources/CubiKit/SessionColor.swift` 抄來的，Cubi 改了顏色這裡要跟著改。對不上只會讓色塊的樣子跟桌上的貓不一樣，貓的顏色還是由 Cubi 照編號決定。在這個 repo 的根目錄執行，`CUBI` 改成 Cubi repo 的位置，兩行都要印出「…一致」：

```bash
CUBI=~/Documents/cubi
diff <(sed -n '/static let colors: \[RGB\] = \[/,/^    \]/p' $CUBI/Sources/CubiKit/SessionColor.swift | /usr/bin/grep -oE '0x[0-9A-F]{6}' | sed 's/^0x/#/') <(sed -n '/cubi-colors:start/,/cubi-colors:end/p' lan-nudge/index.html | /usr/bin/grep -oE '#[0-9A-F]{6}') && echo 色碼一致
diff <(/usr/bin/grep 'static let names' $CUBI/Sources/CubiKit/SessionColor.swift | /usr/bin/grep -oE '"[^"]+"') <(sed -n '/cubi-colors:start/,/cubi-colors:end/p' lan-nudge/index.html | /usr/bin/grep -oE '\["[^"]+"' | cut -c2-) && echo 色名一致
```

**私鑰放在 GitHub 的風險**：能改這個 repo 的 workflow 又能讓 `release` 環境被核准的人，拿得到私鑰，可以簽出通過 `install.sh` 檢查的假輔助程式。影響只限這個套件：Cubi.app 用的是另一張憑證。懷疑外洩時：
- 重建憑證、換 secrets，`REQUIREMENT` 只留新憑證的 H 並 commit，再發新版（照下面「換憑證時 SHA-1 一定會變」那段做）。
- 已經裝好的人要再跑一次 `install.sh` 換成新版，並重新允許系統權限。在那之前，他們裝的還是舊憑證簽的版本，用外洩私鑰簽的假輔助程式可能沿用這些權限。
- 之後用 `LAN_NUDGE_VERSION` 指定舊版安裝會失敗：舊版是舊憑證簽的。

**憑證到期**：`cubi-lan-nudge` 有效到 2036-11-22。
- 到期後，`codesign` 找不到這個身分，簽不出新版。這是實測：同類型的自簽測試憑證過期後，回報 `no identity found`。
- 已經裝好的輔助程式應該照常可用（推論）。依據：用同類型、沒有 timestamp 的自簽測試憑證，在過期前簽好，過期後 `codesign --verify --strict -R` 通過、可以執行、鑰匙圈也照常可用；但只驗了過期後一分鐘內。
- 所以到期前一定要換憑證。

換憑證時 SHA-1 一定會變，要做這些事：
- 改 `REQUIREMENT` 並 commit。舊的 `install.sh` 會擋下新版。
- **改 `REQUIREMENT` 和發新版要連著做**：`curl` 拿的是 main 的 `install.sh`、下載的是最新的 Release。新的 `REQUIREMENT` 進了 main、但新版 Release 還沒出來時，所有新安裝都會被擋。
- 重新匯出 `.p12`，更新 Environment `release` 的 `LAN_NUDGE_CERT_P12` 與 `LAN_NUDGE_CERT_PASSWORD`。
- 輔助程式換新的鑰匙圈標籤（見「輔助程式」）。在對方清單上，它會變成一台新裝置。
- 系統權限可能要重新給。

## 輔助程式

- 啟動後 5 秒內沒有從 stdin 收到 Cubi 的 `{"type":"hello","protocol":1}`（Cubi 0.3.0 起多一個 `features`，列出它另外會的，例如 `face`；沒有或不是字串陣列就當成沒有），就直接結束（exit 64），不開任何網路功能。所以從面板、hook 或終端機直接執行它都不會動作。收到的是別的 protocol 版本時，在 stderr 說明後以 0 結束，Cubi 不會一直重開它。
- 要先有顯示名稱才開始，跟 App 第一次開啟時一樣：沒有名稱時不監聽、不公告、不瀏覽，也不碰鑰匙圈，`state` 回 `needsName: true`。名稱由套件面板經 Cubi 傳進來（`call` 動作 `set-name`，參數 `name`），拿掉控制字元後最多 40 字，存在輔助程式自己的偏好設定（`cc.dotdot.cubi-lan-nudge` 的 `displayName`）。不會拿這台 Mac 的電腦名稱來用，因為那常常是使用者的真名。
- 身分存在登入鑰匙圈，標籤是 `Cubi LAN Nudge Helper Identity`（也是憑證的 CN，對方看得到），跟 App 的 `LAN Nudge Identity` 分開：同一台 Mac 上的 App 與套件版，在別人的清單上是兩台裝置。第一次設定名稱時才建立。私鑰只有建立它的那個簽章（同一張憑證、同一個 bundle identifier）用得了；換憑證或換 identifier 的版本要用新的標籤，對方清單上會是一台新裝置。
- 收：請求照 App 的 `ReceiveGate` 規則（暫停接收、限流、去重）判斷，通過了就請 Cubi 畫浮層（`present`，附帶訊息時一起帶上，`seconds` 是要顯示幾秒），等 Cubi 回答（最多 1.5 秒）才回對方 ack。顯示時間由 helper 決定，Cubi 照 `seconds` 顯示，helper 也照同一個數字排下一則。所以「已觸發」跟 App 一樣代表畫面上真的出現了。
- 排隊（App 0.4.0）：Cubi 正在顯示一則時，0.4.0 以後的送出者排進 App 的 `NudgeQueue`（最多 5 則、每人 1 則；開了「點確認才消失」是 10 則、每人 3 則，跟 App 一樣），對方看到「已排隊」；顯示時間（加 App 的 0.3 秒間隔）到了才送下一則；在那之前來的都排在後面，不會插隊。顯示時間照 App：沒訊息 2 秒，有訊息 3 秒加每 10 字 1 秒、最多 8 秒；做鬼臉至少 4 秒（Cubi 至少演 4 秒，helper 照同一個數字排下一則）。下一則 Cubi 顯示不出來（鎖定、休眠）就清掉整個佇列，跟 App 一樣；開了「點確認才消失」則不清，鎖定或主螢幕休眠時新來的照樣排隊，每 5 秒看一次，回來了才顯示（App 也是把鎖定當成忙碌）。舊版送出端讀不懂「已排隊」，照舊回「請稍後再試」。
- Cubi 回「忙碌」（另一個套件的浮層還在）時：那一則回對方「對方目前無法顯示提醒」，佇列保留，2 秒後再試，連續 5 次都忙碌才清掉；這段時間新來的照樣排隊。
- Cubi 顯示不出來（例如鎖定畫面，或 1.5 秒內沒回答）之後 2 秒內，再來的請求回「請稍後再試」、不排隊也不再問 Cubi，讓 `present` 不會快過 Cubi 能收的速度。所以鎖定畫面時，只有第一個送出者收到「對方目前無法顯示提醒」。開了「點確認才消失」時，這段時間新來的改成排隊（見上）。
- 暫停接收：`call` 動作 `set-muted`，參數 `muted` 是 `"true"` 或 `"false"`，存在輔助程式自己的偏好設定；開著時每個請求都回「對方暫停接收」，佇列清空。
- 超～醒目：`call` 動作 `set-loud`，參數 `loud`（`"true"`／`"false"`，偏好設定 `loudNudges`）；開著時每個 `present` 帶 `emphasis: "loud"`，Cubi 在螢幕中央放大顯示。
- 點確認才消失：`call` 動作 `set-sticky`，參數 `sticky`（`"true"`／`"false"`，偏好設定 `stickyNudges`，跟 App 同名）；開著時附訊息的提醒帶 `sticky: true`（只在 Cubi 的 `features` 有 `sticky` 時），Cubi 演完停在右下角等「確認」。helper 不計時放行下一則，等 Cubi 回同一個 id 的 `confirmed` 才回已讀給送來的那台（「點確認時通知對方已讀」開著、對方還在附近的清單上才送，沒送到在 log 寫一行），再隔 0.3 秒顯示下一則。
- 點確認時通知對方已讀：`call` 動作 `set-receipts`，參數 `receipts`（`"true"`／`"false"`，偏好設定 `sendReadReceipts`，跟 App 同名；沒存過就是開，只有存了 false 才關，乾跑讀測試 domain 時也一樣）。只在「點確認才消失」開著時有作用；關掉時按確認照樣顯示下一則，只是不回已讀。
- 桌寵（Cubi 0.4 的 `companion`）：`call` 動作 `set-pet`，參數 `pet`（`"true"`／`"false"`，偏好設定 `petShown`，沒存過就是關）；`set-pet-color`，參數 `color`（`"0"` 到 `"9"` 其中一個，Cubi 那組顏色的編號，偏好設定 `petColor`；沒存過或存的不是其中之一就是 7，也就是 Cubi 沒指定顏色時畫的黃色）。只在 Cubi 的 `features` 有 `companion` 時才送 `{"type":"companion","show":true,"color":N}` 或 `{"type":"companion","show":false}`；0.3 的 Cubi 照存不送，`state` 的 `petSupported` 是 false，升級 Cubi 之後就生效。輔助程式每次啟動時，開關開著就送一次，所以 Cubi 重開或背景服務重啟後貓會回來；開著時改顏色會立刻送新的顏色，關著時只存。服務停掉時 Cubi 自己收起貓，輔助程式不用送。預覽（`CUBI_RENDER=1`）一律不送。貓是 Cubi 畫的；`manifest.json` 的 `service.events` 要列 `companion`，沒列的 Cubi 會丟掉。
- 預覽（Cubi 的 `--render-panel --with-service`，環境有 `CUBI_RENDER=1`）：讀已存的名稱與接收設定，但不寫回、不上網路、不碰鑰匙圈；`state` 的 `problem` 說明是預覽。測試要連讀都避開使用者的設定時，加環境變數 `LAN_NUDGE_DEFAULTS_SUITE=<另一個 defaults 名稱>`：只讀那一個 domain（`persistentDomain(forName:)`，不經輔助程式自己的設定），一樣不寫回；空字串或 `cc.dotdot.cubi-lan-nudge` 本身會讓它結束（exit 64）。沒有 `CUBI_RENDER=1` 時這個變數不起作用。
- 做鬼臉（App 0.5.0）：Cubi 的 `features` 有 `face` 就請 Cubi 畫做鬼臉；沒有的 Cubi 改畫敲門，泡泡寫「做鬼臉」（有訊息時「做鬼臉：…」，跟 Cubi 一樣以字數算，最多 60 字）。送做鬼臉給 0.5.0 以前的 App，對方回 invalid，面板寫「對方的 LAN Nudge 版本太舊，收不到做鬼臉」。
- 已讀（App 0.5.0）：對方開了「點確認才消失」並按確認時，會回一個已讀。只認我們送出、對方收下（已觸發或已排隊）的那一則，只認原本送去的那台、只認一次（App 的 `SentLog`，記最近 50 則）；認得的在島上顯示「X 已讀」，面板寫「最近：X 已讀」。暫停接收時照樣回對方收到，但不顯示。我們這邊開了「點確認才消失」（且「點確認時通知對方已讀」開著）時也會送出已讀（見上）。
- 狀態：以 `state` 交給 Cubi，最多每秒一次、最後一次變化一定送出：`{"needsName","name","muted","loud","sticky","receipts","problem","lastRead","scanning","scanResult","pet","petColor","petSupported","peers":[{"id","name"}]}`。`peers` 最多 50 台，id 超過 64 bytes 的不列；名稱拿掉控制字元、最多 40 字（記住的人是名字最多 35 字再接「（VPN）」，長名字也不會截掉後綴），同名時加上指紋的前 4 個十六進位字；整行超過 Cubi 的 16384 bytes 時從尾端少列幾台。
- 送：Cubi 的 `call`，動作 `send`，參數 `peer`（清單裡的 id）、`effect`（`knock`、`zap`、`shake`、`face`）與選填的 `message`（照 App 清理、最多 60 字），回覆 `out.result` 是 App 的結果文字；「已觸發」與「已排隊」的 `ok` 是 true。還沒設定名稱時回錯誤。預覽（Cubi 的 `--render-panel --with-service`）時回「預覽：不送出」。
- 接收用固定的 47123 連接埠（App 0.6.0 的 `Wire.preferredPort`；被占用時改用隨機連接埠）。
- 打招呼（App 0.6.0 的 `hello`）：收到附名字的招呼，用連線的來源位址記下對方、回 displayed；沒附名字的陌生人回 invalid。記住的人沒回應時從清單拿掉；打招呼被系統的區域網路權限擋下（連線本身回報 `localNetworkDenied`）時，`problem` 寫「未允許區域網路存取…」，之後任何一次招呼有回應、或 Bonjour 看到人就清掉；監聽或瀏覽本身的錯誤優先顯示。
- 掃描 VPN：`call` 動作 `scan-vpn`，馬上回「掃描中…」（Cubi 等回覆最多 10 秒，掃描最多約 16 秒），`state` 的 `scanning` 是 true；掃完 `scanResult` 是原版的結果文字（「VPN 上找到 N 台」「VPN 上沒有找到其他 LAN Nudge」「沒有連上 VPN，無法掃描」），留到下一次掃描。掃描中再按回「正在掃描」；預覽時回「預覽：不掃描」。
- 震動晃視窗（App 的 WindowShaker，`helper/Sources/LanNudgeHelper/WindowShaker.swift` 是指向 App 原檔的符號連結）：收到震動、要請 Cubi 畫的時候，先晃前景 App 的焦點視窗 1.1 秒，再把有沒有晃到放進 `present` 的 `windowShaken`，晃到了 Cubi 就不自己晃。沒有「輔助使用」權限、沒有視窗、全螢幕視窗、開了減少動態效果、螢幕鎖定或主螢幕休眠時不晃（鎖定、休眠時 Cubi 也不畫，回 unavailable）。被限流、排隊、暫停接收的請求不會晃；每一則最多只試著晃一次，Cubi 忙碌而重試時改由 Cubi 自己晃。面板的「預覽 › 震動」不晃真實視窗（那時最前面的通常就是面板本身），只晃 Cubi。原版 WindowShaker 用到的 `NudgeView.shakeOffset` 由 `NudgeViewShim.swift` 照 App 的數字提供。
- 輔助使用權限算在輔助程式自己頭上（Cubi 以 disclaim 啟動它）。`state` 的 `accessibility` 是目前有沒有權限，每 5 秒看一次、變了才送；`call` 動作 `request-accessibility` 跳系統詢問（只在使用者按面板的按鈕時；預覽時不跳）。
- 狀態：`call` 動作 `status`，回覆 `out` 就是目前的 `state` 內容。面板打開時 Cubi 可能還沒收到第一個 `state`，就用它問。
- 預覽：`call` 動作 `preview`，參數 `effect` 與選填的 `message`（照 App 清理，跟送出時一樣），只請 Cubi 在這台 Mac 上畫一次（名字是自己的），不送網路，照接收設定畫（超～醒目、點確認才消失都看得到；預覽按確認不會送已讀給任何人）；Cubi 回忙碌或無法顯示時，回覆 `ok` 是 false，`out.error` 說明原因，不排隊。
- 面板（`lan-nudge/index.html`）：沒有名稱時只顯示「先取一個名字」；背景服務沒開時說明去哪裡打開；附近沒人時列出檢查事項；平常是名稱、改名、齒輪、狀態（暫停時是黃色「已暫停」），點齒輪在原地展開「接收設定」（暫停接收、超～醒目、點確認才消失，以及縮排在它底下的「點確認時通知對方已讀」：「點確認才消失」關著時變灰、不能按，勾選狀態保留；最後是「桌寵」，底下一排是 Cubi 的 10 個顏色，滑鼠停在色塊上顯示色名，選中的有外框，Cubi 不會畫桌寵時開關與色塊變灰、寫「桌寵要 Cubi 0.4 以上」，選擇保留）；接收設定跟 Cubi 的設定頁一樣：名稱在左、開關在右、說明在 ⓘ 裡；「最近：X 已讀」在標題列下方；「附近的人」右上角是「掃描 VPN」，底下是提醒與上次的結果；每個人一列，名字右邊是「附訊息…」，下面一行是四個效果按鈕，結果顯示在那一列下方約 5 秒；最下面的「預覽」卡片同樣排法。Cubi 的面板只能是單一個 HTML 檔，所以這個檔超過 300 行也不拆。名稱與訊息的字數照「看到的字」算（40／60）。對方名稱、訊息與錯誤一律當純文字放進頁面。
- 對方的名稱來自對方的 Bonjour 公告或招呼，可以被冒用，跟 App 一樣；送給 Cubi 前會拿掉控制字元、換行與文字方向字元，並限制長度。
- stdin 關閉（Cubi 結束、套件關掉）時結束。
- 套件要的執行檔是 `lan-nudge/bin/lan-nudge-helper`，由 `scripts/build.sh` 建好放進打包的版本；直接從 repo 的 `lan-nudge/` 跑 `cubi --validate-plugin` 會回報找不到執行檔。
- 依賴跟 App 相同：swift-certificates 1.21.1、swift-crypto 5.1.2、swift-asn1 1.7.4，用 exact 版本釘住，`helper/Package.resolved` 記錄同樣的 revision，建置時不另外解析。

## 授權

這個 repo 是 MIT（`LICENSE`）。LAN Nudge 的授權與第三方套件見 `THIRD-PARTY-NOTICES.md`；跟輔助程式一起發佈的 `Licenses.txt` 由 `scripts/licenses.sh` 產生，含每個套件的 NOTICE 與授權全文。
